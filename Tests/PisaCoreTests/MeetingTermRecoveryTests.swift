import XCTest
@testable import PisaCore

final class MeetingTermRecoveryTests: XCTestCase {
    private func recovery(count: Int = 2, vocabulary: String = "") -> MeetingTermRecovery {
        MeetingTermRecovery(turns: (0..<count).map { _ in
            (UUID(), "Для теста возьмём Mindbox", "Для теста возьмём майнд бокс")
        }, vocabulary: vocabulary, curatedAliases: { $0.lowercased() == "mindbox" ? ["майндбокс", "майнд бокс"] : [] })
    }
    private func heard(_ text: String) -> RecognitionAcousticResult {
        .init(text: text, words: text.split(separator: " ").enumerated().map {
            .init(text: String($0.element), start: Double($0.offset) * 0.4, end: Double($0.offset + 1) * 0.4)
        })
    }
    func testRepeatedNameWithIndependentCuratedSpokenAlias() {
        let result = recovery().proposals(text: "Эм майbox на стенде", acoustic: heard("Эм майнд бокс на стенде"), duration: 3)
        XCTAssertEqual(result.first?.text, "Эм Mindbox на стенде")
        XCTAssertEqual(result.first?.repeatedName, true)
        XCTAssertEqual(recovery(count: 1).proposals(text: "Эм майbox на стенде", acoustic: heard("Эм майнд бокс на стенде"), duration: 3).first?.repeatedName, false)
    }
    func testLongEnglishPhraseRequiresIsolatedConfirmation() {
        let result = recovery().proposals(text: "Another orientiрованный Service для нашей группы", acoustic: heard("Another ориентированный Service для нашей группы"), duration: 4)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.repeatedName, false)
        XCTAssertEqual(result.first?.confirmed(by: "ориентированный"), true)
        XCTAssertEqual(result.first?.confirmed(by: "Another ориентированный Service"), false)
        XCTAssertEqual(result.first?.confirmed(by: "организованный"), false)
    }
    func testProtectsExplicitMixedSpellingLiteralAndEnding() {
        for text in ["Эм https://майbox на стенде", "Эм `майbox` на стенде", "Эм path_майbox на стенде", "Эм foo.майbox.ru на стенде", "Эм API'ом на стенде", "Эм APIов на стенде"] {
            XCTAssertTrue(recovery().proposals(text: text, acoustic: heard("Эм Mindbox на стенде"), duration: 3).isEmpty, text)
        }
        XCTAssertTrue(recovery(vocabulary: "майbox").proposals(text: "Эм майbox на стенде", acoustic: heard("Эм Mindbox на стенде"), duration: 3).isEmpty)
    }
    func testExplicitNameSpellingHasPriorityOverLearnedCapitalization() {
        let result = recovery(vocabulary: "MindBOX").proposals(text: "Эм майbox на стенде", acoustic: heard("Эм Mindbox на стенде"), duration: 3)
        XCTAssertEqual(result.first?.text, "Эм MindBOX на стенде")
        XCTAssertEqual(result.first?.repeatedName, false)
    }
    func testRejectsMissingTimingAndChangedAnchors() {
        XCTAssertTrue(recovery().proposals(text: "Эм майbox на стенде", acoustic: heard("Эм Mindbox у стенда"), duration: 3).isEmpty)
        XCTAssertTrue(recovery().proposals(text: "Эм майbox на стенде", acoustic: .init(text: "Эм Mindbox на стенде", words: []), duration: 3).isEmpty)
        XCTAssertTrue(recovery().proposals(text: "Эм майbox на стенде", acoustic: heard("Эм Mindbox на стенде"), duration: 0.1).isEmpty)
    }
    func testUnrelatedStemWithoutRepeatedNameNeedsAudioConfirmation() {
        let result = recovery(count: 0).proposals(text: "Эм чужойbox на стенде", acoustic: heard("Эм Mindbox на стенде"), duration: 3)
        XCTAssertEqual(result.first?.repeatedName, false)
        XCTAssertEqual(result.first?.confirmed(by: "другой"), false)
        let repeated = recovery().proposals(text: "Эм чужойbox на стенде", acoustic: heard("Эм майнд бокс на стенде"), duration: 3)
        XCTAssertEqual(repeated.first?.repeatedName, false)
    }
    func testAmbiguousCuratedAliasIsNotEvidence() {
        let turns = (0..<2).map { _ in (UUID(), "Mindbox Otherbox", "бокс бокс") }
        let recovery = MeetingTermRecovery(turns: turns, vocabulary: "", curatedAliases: { _ in ["бокс"] })
        XCTAssertTrue(recovery.proposals(text: "Эм майbox на стенде", acoustic: heard("Эм бокс на стенде"), duration: 3).isEmpty)
    }
    func testSameTurnDoesNotCountAsRepeatedIndependentSupport() {
        let id = UUID()
        let recovery = MeetingTermRecovery(turns: [(id, "Mindbox", "Mindbox"), (id, "Mindbox", "Mindbox")], vocabulary: "")
        XCTAssertEqual(recovery.proposals(text: "Эм майbox на стенде", acoustic: heard("Эм Mindbox на стенде"), duration: 3).first?.repeatedName, false)
    }
    func testMeetingSizedCorpusWithRealCuratedAliasesReportsStageCosts() {
        // Force catalog initialization outside timing; production reuses the same static catalog.
        XCTAssertTrue(TechnologyVocabulary.curatedSpokenAliases(for: "Mindbox").contains("майнд бокс"))
        let terms = (0..<260).map { "SyntheticTerm" + String($0) }
        XCTAssertFalse(terms.contains("Mindbox"))
        let vocabulary = terms.joined(separator: ", ")
        let damagedIndices = (0..<20).map { 50 + $0 * 70 }
        let damaged = Set(damagedIndices)
        let accepted = Set(damagedIndices.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element))
        let turns = (0..<1_600).map { index -> (id: UUID, primary: String, independent: String) in
            if index < 2 {
                // Exactly two independent mentions, with both catalog pronunciations.
                return (UUID(), "Для теста возьмём Mindbox", index == 0
                    ? "Для теста возьмём майндбокс" : "Для теста возьмём майнд бокс")
            }
            if damaged.contains(index) {
                return (UUID(), "Эм \(accepted.contains(index) ? "майbox" : "чужойbox") на стенде",
                    "Эм майнд бокс на стенде")
            }
            return (UUID(), "Обсудим новый Service для нашей группы", "Обсудим новый Service для нашей группы")
        }
        let acoustic = turns.map { heard($0.independent) }
        let detectionStart = ContinuousClock.now
        let candidates = turns.indices.filter { MeetingTermRecovery.hasMixedToken(turns[$0].primary) }
        let detectionDuration = detectionStart.duration(to: .now)
        XCTAssertEqual(candidates, damagedIndices)

        let buildStart = ContinuousClock.now
        let recovery = MeetingTermRecovery(turns: turns, vocabulary: vocabulary,
            curatedAliases: TechnologyVocabulary.curatedSpokenAliases)
        let buildDuration = buildStart.duration(to: .now)
        let applicationStart = ContinuousClock.now
        var rendered = turns.map(\.primary)
        var automaticCount = 0, proposalCount = 0, refusedCount = 0
        for index in candidates {
            let proposals = recovery.proposals(text: turns[index].primary, acoustic: acoustic[index], duration: 4.5)
            proposalCount += proposals.count
            for proposal in proposals {
                if proposal.repeatedName {
                    rendered[index] = proposal.text
                    automaticCount += 1
                } else if !proposal.confirmed(by: "другое") {
                    refusedCount += 1
                }
            }
        }
        let applicationDuration = applicationStart.duration(to: .now)
        XCTAssertEqual(proposalCount, 20)
        XCTAssertEqual(automaticCount, 10)
        XCTAssertEqual(refusedCount, 10)
        for index in turns.indices {
            let expected = accepted.contains(index) ? "Эм Mindbox на стенде" : turns[index].primary
            XCTAssertEqual(rendered[index], expected, "turn \(index)")
        }
        print("MeetingTermRecovery synthetic 1600 turns / 2h, 260 explicit terms, real warm curated catalog: detection=\(detectionDuration), build=\(buildDuration), application=\(applicationDuration), proposals=\(proposalCount), automatic=\(automaticCount), refused=\(refusedCount); no audio or Qwen inference")
    }

    private func localRecovery(reading: String = "норд клауд", count: Int = 2) -> MeetingTermRecovery {
        MeetingTermRecovery(turns: (0..<count).map { _ in
            (UUID(), "Мы выбрали Nord Cloud для стенда", "Мы выбрали \(reading) для стенда")
        }, vocabulary: "")
    }
    func testLearnsTwoWordNameFromStableAlignedIndependentReadings() {
        let result = localRecovery().proposals(text: "Вчера нордо клод для стенда", acoustic: heard("Сегодня норд клауд для стенда"), duration: 4)
        // A changed left anchor is not evidence; never infer its location.
        XCTAssertTrue(result.isEmpty)
        let accepted = localRecovery().proposals(text: "Мы выбрали нордо клод для стенда", acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4)
        XCTAssertEqual(accepted.count, 1)
        XCTAssertEqual(accepted.first?.text, "Мы выбрали Nord Cloud для стенда")
        XCTAssertEqual(accepted.first?.repeatedName, false)
        XCTAssertEqual(accepted.first?.confirmed(by: "Nord Cloud"), true)
        XCTAssertEqual(accepted.first?.confirmed(by: "норд клауд"), false)
        XCTAssertEqual(accepted.first?.confirmed(by: "Nord"), false)
        XCTAssertEqual(accepted.first?.confirmed(by: "не Nord Cloud"), false)
    }
    func testLeadingHesitationAndDifferentLengthsRetainUneditedPunctuation() {
        let proposal = localRecovery().proposals(text: "Uh, нордоклод для стенда.", acoustic: heard("Эм норд клауд для стенда"), duration: 4).first
        XCTAssertEqual(proposal?.text, "Uh, Nord Cloud для стенда.")
        XCTAssertEqual(proposal?.repeatedName, false)
    }
    func testLocalNameDifferenceDoesNotRequireOtherDistantWordsToAgree() {
        let proposal = localRecovery().proposals(text: "Вчера мы выбрали нордо клод для стенда быстро.", acoustic: heard("Сегодня мы выбрали норд клауд для стенда медленно"), duration: 5).first
        XCTAssertEqual(proposal?.text, "Вчера мы выбрали Nord Cloud для стенда быстро.")
        XCTAssertEqual(proposal?.repeatedName, false)
    }
    func testStableDirectLatinTwoWordEvidenceAlsoWorks() {
        let recovery = localRecovery(reading: "Nord Cloud")
        let proposal = recovery.proposals(text: "Мы выбрали нордо клод для стенда", acoustic: heard("Мы выбрали Nord Cloud для стенда"), duration: 4).first
        XCTAssertEqual(proposal?.replacement, "Nord Cloud")
        XCTAssertEqual(proposal?.repeatedName, false)
    }
    func testSingleUnstableOrUnalignedMentionsDoNotCreateNewAlias() {
        XCTAssertTrue(localRecovery(count: 1).proposals(text: "Мы выбрали нордоклод для стенда", acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4).isEmpty)
        let unstable = MeetingTermRecovery(turns: [(UUID(), "Мы выбрали Nord Cloud для стенда", "Мы выбрали норд клауд для стенда"),
            (UUID(), "Мы выбрали Nord Cloud для стенда", "Мы выбрали другой клауд для стенда")], vocabulary: "")
        XCTAssertTrue(unstable.proposals(text: "Мы выбрали нордоклод для стенда", acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4).isEmpty)
        let unaligned = MeetingTermRecovery(turns: (0..<2).map { _ in (UUID(), "Nord Cloud", "норд клауд") }, vocabulary: "")
        XCTAssertTrue(unaligned.proposals(text: "Мы выбрали нордоклод для стенда", acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4).isEmpty)
    }
    func testNewPathProtectsNegationEnglishExplicitSpellingAndClauseBoundaries() {
        for text in ["Мы выбрали не клауд для стенда", "Мы выбрали no cloud для стенда", "Мы выбрали API'ем для стенда", "Мы выбрали нордо, клод для стенда", "Мы выбрали нордо 42 для стенда", "Мы выбрали `нордо клод` для стенда"] {
            XCTAssertTrue(localRecovery().proposals(text: text, acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4).isEmpty, text)
        }
        let protected = MeetingTermRecovery(turns: (0..<2).map { _ in (UUID(), "Мы выбрали Nord Cloud для стенда", "Мы выбрали норд клауд для стенда") }, vocabulary: "нордо")
        XCTAssertTrue(protected.proposals(text: "Мы выбрали нордо клод для стенда", acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4).isEmpty)
    }
    func testNewPathRejectsAmbiguousNamesMissingTimesAndOverlap() {
        let turns = ["Nord Cloud", "West Cloud"].flatMap { name in (0..<2).map { _ in (UUID(), "Мы выбрали \(name) для стенда", "Мы выбрали норд клауд для стенда") } }
        let ambiguous = MeetingTermRecovery(turns: turns, vocabulary: "")
        XCTAssertTrue(ambiguous.proposals(text: "Мы выбрали нордоклод для стенда", acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4).isEmpty)
        XCTAssertTrue(localRecovery().proposals(text: "Мы выбрали нордоклод для стенда", acoustic: .init(text: "Мы выбрали норд клауд для стенда", words: []), duration: 4).isEmpty)
        let reading = heard("Мы выбрали норд клауд для стенда")
        let overlap = RecognitionAcousticResult(text: reading.text, words: reading.words.enumerated().map { index, word in
            .init(text: word.text, start: index == 2 ? 0 : word.start, end: word.end)
        })
        XCTAssertTrue(localRecovery().proposals(text: "Мы выбрали нордоклод для стенда", acoustic: overlap, duration: 4).isEmpty)
    }

    func testMixedWordBetweenCuratedITAnchorsRequiresExactUnpromptedConfirmation() {
        let recovery = MeetingTermRecovery(turns: [(UUID(), "Alpha и Beta", "альфа и бета")], vocabulary: "",
            curatedAliases: { ["Alpha": ["альфа"], "Beta": ["бета"]][$0] ?? [] })
        let short = recovery.proposals(text: "Alpha cаching Beta.", acoustic: heard("альфа кэширование бета"), duration: 1.3).first
        XCTAssertEqual(short?.text, "Alpha кэширование Beta.")
        XCTAssertEqual(short?.repeatedName, false)
        XCTAssertEqual(short?.confirmed(by: "кэширование"), true)
        XCTAssertEqual(short?.confirmed(by: "нет кэширования"), false)
        let long = recovery.proposals(text: "Вчера Alpha cаching Beta помог проверить новый стенд и обсудить другие детали.",
            acoustic: heard("Вчера альфа кэширование бета помог проверить новый стенд и обсудить другие детали"), duration: 10).first
        XCTAssertEqual(long?.replacement, "кэширование")
        XCTAssertEqual(long?.repeatedName, false)
        // Missing pronunciations cannot be replaced by approximate transliteration.
        XCTAssertTrue(MeetingTermRecovery(turns: [], vocabulary: "").proposals(text: "Alpha cаching Beta", acoustic: heard("альфа кэширование бета"), duration: 2).isEmpty)
        for original in ["Alpha caching Beta", "Alpha API'ом Beta", "Alpha APIов Beta", "Alpha `cаching` Beta"] {
            XCTAssertTrue(recovery.proposals(text: original, acoustic: heard("альфа кэширование бета"), duration: 2).isEmpty)
        }
    }
    func testNewAliasesCannotLearnCodeOrURLAndRespectExplicitCapitalization() {
        for spelling in ["`Nord Cloud`", "https://Nord Cloud", "path_Nord Cloud"] {
            let recovery = MeetingTermRecovery(turns: (0..<2).map { _ in (UUID(), "Мы выбрали \(spelling) для стенда", "Мы выбрали норд клауд для стенда") }, vocabulary: "")
            XCTAssertTrue(recovery.proposals(text: "Мы выбрали нордоклод для стенда", acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4).isEmpty)
        }
        let recovery = MeetingTermRecovery(turns: (0..<2).map { _ in (UUID(), "Мы выбрали Nord Cloud для стенда", "Мы выбрали норд клауд для стенда") }, vocabulary: "NORD CLOUD")
        XCTAssertEqual(recovery.proposals(text: "Мы выбрали нордоклод для стенда", acoustic: heard("Мы выбрали норд клауд для стенда"), duration: 4).first?.replacement, "NORD CLOUD")
    }
    func testNewAliasCannotHideReversedOrOverlappingInternalWordTimes() {
        let source = "Мы выбрали нордоклод для стенда", base = heard("Мы выбрали норд клауд для стенда")
        for start in [0.0, 0.9, Double.nan] {
            let damaged = RecognitionAcousticResult(text: base.text, words: base.words.enumerated().map { index, word in
                .init(text: word.text, start: index == 3 ? start : word.start, end: word.end)
            })
            XCTAssertTrue(localRecovery().proposals(text: source, acoustic: damaged, duration: 4).isEmpty)
        }
    }
    func testProductionGateAndThreeWordSpanDoNotAutoReplaceOrdinaryRussian() {
        let recovery = localRecovery()
        let reading = heard("Мы выбрали норд клауд для стенда")
        XCTAssertEqual(recovery.mayPropose(text: "Мы выбрали Nord Cloud для стенда", acoustic: reading), false)
        XCTAssertEqual(recovery.mayPropose(text: "Мы выбрали другой продукт для стенда", acoustic: heard("Мы выбрали другой продукт для стенда")), false)
        let proposal = recovery.proposals(text: "Мы выбрали новый другой продукт для стенда", acoustic: reading, duration: 4).first
        XCTAssertEqual(proposal?.repeatedName, false)
        XCTAssertEqual(proposal?.confirmed(by: "новый другой продукт"), false)
        XCTAssertTrue(recovery.proposals(text: "Мы выбрали новый другой продукт для стенда", acoustic: heard("Мы выбрали новый другой продукт для стенда"), duration: 4).isEmpty)
    }
    func testProductionGateAcrossMeetingSizedNewNameCorpus() {
        let terms = (0..<260).map { "SyntheticTerm" + String($0) }.joined(separator: ", ")
        let turns = (0..<1600).map { index -> (id: UUID, primary: String, independent: String) in
            if index < 2 { return (UUID(), "Мы выбрали Nord Cloud для стенда", "Мы выбрали норд клауд для стенда") }
            if index % 80 == 0 { return (UUID(), "Мы выбрали нордо клод для стенда", "Мы выбрали норд клауд для стенда") }
            return (UUID(), "Обсудим новый Service для нашей группы", "Обсудим новый Service для нашей группы")
        }
        let readings = turns.map { heard($0.independent) }
        let start = ContinuousClock.now
        let recovery = MeetingTermRecovery(turns: turns, vocabulary: terms)
        let built = ContinuousClock.now
        var gated = 0, proposed = 0
        for i in turns.indices where recovery.mayPropose(text: turns[i].primary, acoustic: readings[i]) {
            gated += 1
            let proposals = recovery.proposals(text: turns[i].primary, acoustic: readings[i], duration: 4)
            XCTAssertTrue(proposals.allSatisfy { !$0.repeatedName })
            proposed += proposals.count
        }
        XCTAssertEqual(gated, 19)
        XCTAssertEqual(proposed, 19)
        print("MeetingTermRecovery production gate1600/260: build=\(start.duration(to: built)), gate+application=\(built.duration(to: .now)), gated=\(gated), proposed=\(proposed); no ASR")
    }

    func testDistantZeroAndSharedTimesDoNotRejectGoodLocalName() {
        let source = "Мы выбрали нордоклод для стенда и новых данных"
        let base = heard("Мы выбрали норд клауд для стенда и новых данных")
        for shared in [false, true] {
            let acoustic = RecognitionAcousticResult(text: base.text, words: base.words.enumerated().map { index, word in
                if index == 7 { return .init(text: word.text, start: 2.8, end: shared ? 3.2 : 2.8) }
                if index == 8 { return .init(text: word.text, start: 2.8, end: 3.2) }
                return word
            })
            XCTAssertEqual(localRecovery().proposals(text: source, acoustic: acoustic, duration: 4).first?.replacement, "Nord Cloud")
        }
        let nearbyZero = RecognitionAcousticResult(text: base.text, words: base.words.enumerated().map { index, word in
            .init(text: word.text, start: word.start, end: index == 3 ? word.start : word.end)
        })
        XCTAssertTrue(localRecovery().proposals(text: source, acoustic: nearbyZero, duration: 4).isEmpty)
    }
    func testUnrelatedURLDoesNotBlockLegacyIndependentNameSupport() {
        let recovery = MeetingTermRecovery(turns: (0..<2).map { _ in
            (UUID(), "Мы выбрали Zentra для стенда https://example.invalid", "Мы выбрали центра для стенда https://example.invalid")
        }, vocabulary: "", curatedAliases: { $0 == "Zentra" ? ["центра"] : [] })
        let proposal = recovery.proposals(text: "Мы выбрали цеntra для стенда", acoustic: heard("Мы выбрали центра для стенда"), duration: 4).first
        XCTAssertEqual(proposal?.replacement, "Zentra")
        XCTAssertEqual(proposal?.repeatedName, true)
        let fromURL = MeetingTermRecovery(turns: (0..<2).map { _ in
            (UUID(), "Мы выбрали https://Zentra для стенда", "Мы выбрали центра для стенда")
        }, vocabulary: "", curatedAliases: { $0 == "Zentra" ? ["центра"] : [] })
        XCTAssertEqual(fromURL.proposals(text: "Мы выбрали цеntra для стенда", acoustic: heard("Мы выбрали центра для стенда"), duration: 4).first?.repeatedName, false)
    }

    private func isolatedWord(_ word: String, start: Double = 0.2, end: Double = 0.7) -> RecognitionAcousticResult {
        .init(text: word, words: [.init(text: word, start: start, end: end)])
    }
    func testSingleIndependentTransliterationWordRequiresExactIsolatedVerifier() {
        let recovery = MeetingTermRecovery(turns: [], vocabulary: "")
        let proposal = recovery.proposals(text: "Alpha (integraционный), Service!", acoustic: isolatedWord("интеграционный"), duration: 0.8).first
        XCTAssertEqual(proposal?.text, "Alpha (интеграционный), Service!")
        XCTAssertEqual(proposal?.repeatedName, false)
        XCTAssertEqual(proposal?.audio.lowerBound ?? -1, 0.12, accuracy: 0.000001)
        XCTAssertEqual(proposal?.audio.upperBound ?? -1, 0.78, accuracy: 0.000001)
        XCTAssertEqual(proposal?.confirmed(by: "Интеграционный!"), true)
        XCTAssertEqual(proposal?.confirmed(by: "интеграционные"), false)
        XCTAssertEqual(proposal?.confirmed(by: "не интеграционный"), false)
        XCTAssertEqual(proposal?.confirmed(by: "Alpha интеграционный Service"), false)
        XCTAssertEqual(recovery.proposals(text: "koordinaционный", acoustic: isolatedWord("координационный"), duration: 0.8).first?.replacement, "координационный")
    }
    func testNoAnchorFallbackRejectsPartialTransliterationShortEndingsAndITSpellings() {
        let recovery = MeetingTermRecovery(turns: [], vocabulary: "")
        for source in ["Alpha kardinaционный Service", "Alpha Integraционный Service", "Alpha inteGraционный Service", "Alpha APIционный Service", "Alpha integraционный1 Service", "Alpha https://integraционный Service", "Alpha `integraционный` Service", "Alpha integraционный koordinaционный Service", "Alpha не integraционный Service"] {
            XCTAssertTrue(recovery.proposals(text: source, acoustic: isolatedWord("интеграционный"), duration: 0.8).isEmpty, source)
        }
        XCTAssertTrue(recovery.proposals(text: "Alpha integraция Service", acoustic: isolatedWord("интеграция"), duration: 0.8).isEmpty)
        XCTAssertTrue(recovery.proposals(text: "Alpha goрутинами Service", acoustic: isolatedWord("горутинами"), duration: 0.8).isEmpty)
        XCTAssertTrue(recovery.proposals(text: "Alpha интеграционный Service", acoustic: isolatedWord("интеграционный"), duration: 0.8).isEmpty)
        XCTAssertTrue(recovery.proposals(text: "Alpha integrational Service", acoustic: isolatedWord("интеграционный"), duration: 0.8).isEmpty)
        // Missing initial phonemes must not be completed using the source spelling.
        XCTAssertTrue(recovery.proposals(text: "Alpha integraционный Service", acoustic: isolatedWord("грационный"), duration: 0.8).isEmpty)
    }
    func testNoAnchorFallbackRejectsAmbiguousAcousticReadingsAndBadTimes() {
        let recovery = MeetingTermRecovery(turns: [], vocabulary: "")
        let source = "Alpha integraционный Service"
        XCTAssertTrue(recovery.proposals(text: source, acoustic: heard("интеграционный сервис"), duration: 0.8).isEmpty)
        XCTAssertTrue(recovery.proposals(text: source, acoustic: isolatedWord("неинтеграционный"), duration: 0.8).isEmpty)
        XCTAssertTrue(recovery.proposals(text: source, acoustic: isolatedWord("інтеграционный"), duration: 0.8).isEmpty)
        for (start, end) in [(0.7, 0.2), (0.2, 0.2), (-0.1, 0.7), (0.2, 0.9), (Double.nan, 0.7)] {
            XCTAssertTrue(recovery.proposals(text: source, acoustic: isolatedWord("интеграционный", start: start, end: end), duration: 0.8).isEmpty)
        }
        XCTAssertTrue(recovery.proposals(text: source, acoustic: isolatedWord("интеграционный"), duration: 5).isEmpty)
    }
    func testNoAnchorFallbackProtectsExplicitAndCuratedLatinStems() {
        for vocabulary in ["integra", "integraционный", "интеграционный"] {
            XCTAssertTrue(MeetingTermRecovery(turns: [], vocabulary: vocabulary).proposals(text: "Alpha integraционный Service", acoustic: isolatedWord("интеграционный"), duration: 0.8).isEmpty)
        }
        let knownStem = MeetingTermRecovery(turns: [], vocabulary: "", curatedAliases: { $0 == "integra" ? ["интегра"] : [] })
        // Even when target turns are supplied, a catalog IT stem is not reinterpreted.
        let withTurn = MeetingTermRecovery(turns: [(UUID(), "Alpha integraционный Service", "интеграционный")], vocabulary: "", curatedAliases: { $0 == "integra" ? ["интегра"] : [] })
        XCTAssertTrue(withTurn.proposals(text: "Alpha integraционный Service", acoustic: isolatedWord("интеграционный"), duration: 0.8).isEmpty)
        XCTAssertTrue(knownStem.proposals(text: "Alpha integraционный Service", acoustic: isolatedWord("интеграционный"), duration: 0.8).isEmpty)
    }

}
