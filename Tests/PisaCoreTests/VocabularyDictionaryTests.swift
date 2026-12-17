import XCTest
@testable import PisaCore

final class VocabularyDictionaryTests: XCTestCase {
    func testSavingPreferencesRetainsVariantsFromPreviousBuilds() throws {
        var previous = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Preferences())) as? [String: Any])
        let saved = ["C&B": ["CnB", "си эн би"]]
        previous["storedVocabularyVariants"] = saved
        var preferences = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: previous))
        preferences.vocabulary = "C&B"
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(preferences)) as? [String: Any])
        XCTAssertEqual(stored["storedVocabularyVariants"] as? [String: [String]], saved)
    }

    func testEntriesSplitMixedSeparatorsSkipEmptyAndKeepDistinctOccurrences() {
        let source = " , API;\r\n  👩🏽‍💻 Геопэй \nAPI;; "
        let entries = VocabularyDictionary.entries(in: source)
        XCTAssertEqual(entries.map(\.text), ["API", "👩🏽‍💻 Геопэй", "API"])
        XCTAssertEqual(Set(entries.map(\.id)).count, 3)
        XCTAssertEqual(entries, VocabularyDictionary.entries(in: source))
    }

    func testReplacementChangesOnlySelectedUnicodeRangeAndKeepsExplicitForm() throws {
        let source = "👩🏽‍💻 Старт;  LLM \r\n API,\tХвост "
        let selected = VocabularyDictionary.entries(in: source)[1]
        let result = try VocabularyDictionary.replacing(selected, with: " LLM'ки ", in: source)
        XCTAssertEqual(Array(result.utf8), Array("👩🏽‍💻 Старт;  LLM'ки \r\n API,\tХвост ".utf8))
    }

    func testRemovalTouchesOnlySelectedDuplicateAndRestoresExactBytes() throws {
        let source = "API;  API \r\nХвост"
        let removal = try VocabularyDictionary.removing(VocabularyDictionary.entries(in: source)[1], from: source)
        XCTAssertEqual(removal.vocabulary, "API;   \r\nХвост")
        XCTAssertEqual(Array(try removal.restoring(in: removal.vocabulary).utf8), Array(source.utf8))
    }

    func testStaleOperationsFailEvenWhenSelectedTextStillExists() throws {
        let source = "API;LLM"
        let entry = VocabularyDictionary.entries(in: source)[1]
        for changed in ["XPI;LLM", "API;LLMы", "X;API;LLM"] {
            XCTAssertThrowsError(try VocabularyDictionary.replacing(entry, with: "ИИ", in: changed))
            XCTAssertThrowsError(try VocabularyDictionary.removing(entry, from: changed))
        }
        let removal = try VocabularyDictionary.removing(entry, from: source)
        XCTAssertThrowsError(try removal.restoring(in: "XPI;"))
    }

    func testAppendAllowsOldEntryEditsAndUndoPreservesAppendedTerm() throws {
        let source = " API; LLM "
        let entry = VocabularyDictionary.entries(in: source)[1]
        XCTAssertEqual(try VocabularyDictionary.replacing(entry, with: "ИИ", in: source + "\nНовый"), " API; ИИ \nНовый")
        let removal = try VocabularyDictionary.removing(entry, from: source)
        let appended = TranscriptTerms.adding("Новый", to: removal.vocabulary)
        XCTAssertEqual(try removal.restoring(in: appended), source + "\nНовый")
    }

    func testUndoSoleEntryAfterAppendKeepsEntriesSeparate() throws {
        let removal = try VocabularyDictionary.removing(VocabularyDictionary.entries(in: "API")[0], from: "API")
        XCTAssertEqual(try removal.restoring(in: TranscriptTerms.adding("Новый", to: removal.vocabulary)), "API\nНовый")
    }

    func testUndoSoleEntryWithWhitespaceAfterAdditionPreservesOriginalSpacing() throws {
        let source = "  API \t"
        let removal = try VocabularyDictionary.removing(VocabularyDictionary.entries(in: source)[0], from: source)
        XCTAssertEqual(removal.vocabulary, "   \t")
        let appended = TranscriptTerms.adding("Новый", to: removal.vocabulary)
        XCTAssertEqual(try removal.restoring(in: appended), "  API \t\nНовый")
        XCTAssertThrowsError(try removal.restoring(in: " "))
    }

    func testUndoTrailingEntryBeforeCarriageReturnAndAppendedNewlineUsesUTF8Boundary() throws {
        let source = "API\rLLM"
        let removal = try VocabularyDictionary.removing(VocabularyDictionary.entries(in: source)[1], from: source)
        XCTAssertEqual(removal.vocabulary, "API\r")
        let appended = TranscriptTerms.adding("Новый", to: removal.vocabulary)
        XCTAssertEqual(appended, "API\r\nНовый")
        XCTAssertEqual(try removal.restoring(in: appended), "API\rLLM\nНовый")
    }

    func testReplacementRejectsEmptyInvalidAndDuplicatesButAllowsUnchangedValue() throws {
        let source = "API;Северный Атлас;LLM’ки"
        let entry = VocabularyDictionary.entries(in: source)[0]
        for invalid in [" ", "123", "Один,два", "Один;два", "Один\rдва", "Один\nдва", "северный\u{00a0}атлас", "LLM'ки"] {
            XCTAssertThrowsError(try VocabularyDictionary.replacing(entry, with: invalid, in: source))
        }
        XCTAssertEqual(try VocabularyDictionary.replacing(entry, with: "API", in: source), source)
    }

    func testBatchClassifiesSequentialDuplicatesInvalidAndEmptyFields() {
        let source = " API; Северный Атлас "
        let batch = VocabularyDictionary.preview("api;Геопэй\nгеопэй,123;;северный\u{00a0}атлас\rLLM", vocabulary: source)
        XCTAssertEqual(batch.additions, ["Геопэй", "LLM"])
        XCTAssertEqual(batch.duplicates, ["api", "геопэй", "северный\u{00a0}атлас"])
        XCTAssertEqual(batch.invalid, ["123"])
        XCTAssertEqual(batch.emptyCount, 1)
        XCTAssertEqual(batch.vocabulary, source + "\nГеопэй\nLLM")
    }

    func testUnchangedReplacementOfLegacyDuplicatePreservesOriginalBytes() throws {
        let source = " API; API \r\n"
        let entry = VocabularyDictionary.entries(in: source)[1]
        let updated = try VocabularyDictionary.replacing(entry, with: "API", in: source)
        XCTAssertEqual(Array(updated.utf8), Array(source.utf8))
    }

    func testLiteralReplacementRejectsEquivalentApostropheSpellingsBeforeFamilyNormalization() throws {
        let source = "API;LLM’ки;О’Коннор Атлас"
        let entry = VocabularyDictionary.entries(in: source)[0]
        for duplicate in ["LLM'ки", "о'коннор\u{00a0}атлас"] {
            XCTAssertThrowsError(try VocabularyDictionary.replacing(entry, with: duplicate, in: source))
        }
    }

    func testLiteralReplacementPreservesDifferenceBetweenYeAndYo() throws {
        let source = "API;Семен О’Коннор"
        let entry = VocabularyDictionary.entries(in: source)[0]
        XCTAssertEqual(try VocabularyDictionary.replacing(entry, with: "Семён О'Коннор", in: source),
                       "Семён О'Коннор;Семен О’Коннор")
    }

    func testCanonicalEquivalentSourceChangeIsStale() {
        let source = "Caf\u{00e9};API"
        let entry = VocabularyDictionary.entries(in: source)[1]
        XCTAssertThrowsError(try VocabularyDictionary.removing(entry, from: "Cafe\u{0301};API"))
    }

    func testCrossScriptNumericAbbreviationsCanCoexistAndMatchingEntryFindsExistingForms() throws {
        let previewLatin = VocabularyDictionary.preview("2GIS", vocabulary: "2ГИС\n2GIS Pro")
        XCTAssertEqual(previewLatin.additions, ["2GIS"])
        XCTAssertEqual(previewLatin.duplicates, [])
        XCTAssertTrue(VocabularyDictionary.entries(in: previewLatin.vocabulary).map(\.text).contains("2GIS"))

        let previewCyrillic = VocabularyDictionary.preview("2ГИС", vocabulary: "2GIS\n2GIS Pro")
        XCTAssertEqual(previewCyrillic.additions, ["2ГИС"])
        XCTAssertEqual(previewCyrillic.duplicates, [])

        let renameSource = "2ГИС\nЧерновик"
        let renameEntry = VocabularyDictionary.entries(in: renameSource)[1]
        XCTAssertEqual(try VocabularyDictionary.replacing(renameEntry, with: "2GIS", in: renameSource), "2ГИС\n2GIS")

        let analysis = VocabularyDictionary.analyzeListDraft(current: ["2ГИС", "2GIS Pro"], draft: "2ГИС\n2GIS Pro\n2GIS")
        XCTAssertEqual(analysis.added, 1)
        XCTAssertEqual(analysis.duplicates, 0)
        XCTAssertTrue(analysis.resolvedTerms.contains("2GIS"))

        XCTAssertNil(VocabularyDictionary.matchingEntry(for: "2GIS", in: "2ГИС\n2GIS Pro"))
        XCTAssertEqual(VocabularyDictionary.matchingEntry(for: "2ГИС'ом", in: "2ГИС")?.text, "2ГИС")
        XCTAssertEqual(VocabularyDictionary.matchingEntry(for: "2гис'е", in: "2ГИС")?.text, "2ГИС")
        XCTAssertEqual(VocabularyDictionary.matchingEntry(for: "2gis", in: "2GIS")?.text, "2GIS")
        XCTAssertEqual(VocabularyDictionary.matchingEntry(for: "северный\u{00a0}атлас", in: "Северный Атлас")?.text, "Северный Атлас")
    }

    func testAnalyzeListDraftMatchesReferenceSemanticsAcrossMixedCases() {
        let cases: [(current: [String], draft: String)] = [
            (
                current: ["API", "Семен", "LLM’ки", "2ГИС", "О’Коннор  Атлас", "Удалённый"],
                draft: """
                API, api, Семён
                Семен; LLM'ки
                LLM
                LLM'ки
                2ГИС'а
                2GIS
                2гис'е
                KPI'шки
                KPI
                О'Коннор Атлас
                123
                ---
                Северный\u{00a0}Атлас
                северный атлас
                """
            ),
            (
                current: ["ПО", "Ёлка", "API"],
                draft: "по\r\nПО'шка\nпо'шка\nЕлка\nЁлка\n"
            ),
            (
                current: ["2ГИС", "2GIS"],
                draft: "2ГИС\n2GIS\n2гис'а\n2ГИС'ом"
            ),
            (
                current: ["API", "LLM"],
                draft: " , ;\r\n "
            ),
            (
                current: ["API", "LLM"],
                draft: "LLM\nAPI"
            )
        ]

        for (index, testCase) in cases.enumerated() {
            let actual = VocabularyDictionary.analyzeListDraft(current: testCase.current, draft: testCase.draft)
            let expected = referenceAnalyzeListDraft(current: testCase.current, draft: testCase.draft)
            XCTAssertEqual(actual, expected, "Mismatch in case \(index)")
        }
    }

    func testAnalyzeListDraftNormalizesAbbreviationEndingsAndTracksCounts() {
        let current = ["API", "Семен", "Удалить"]
        let draft = """
        api
        Семён
        LLM
        LLM'ки
        KPI'шки
        KPI
        123
        """
        let analysis = VocabularyDictionary.analyzeListDraft(current: current, draft: draft)
        XCTAssertEqual(analysis.resolvedTerms, ["api", "Семён", "LLM", "KPI"])
        XCTAssertEqual(analysis.invalidTerms, ["123"])
        XCTAssertEqual(analysis.added, 4)
        XCTAssertEqual(analysis.removed, 3)
        XCTAssertEqual(analysis.duplicates, 2)
        XCTAssertTrue(analysis.hasChanges)
    }

    func testAnalyzeListDraftDeduplicatesVariantsAndPreservesExistingCasing() {
        let apostrophe = VocabularyDictionary.analyzeListDraft(current: ["O'Reilly"], draft: "O’Reilly\nO'Reilly")
        XCTAssertEqual(apostrophe.resolvedTerms, ["O'Reilly"])
        XCTAssertEqual(apostrophe.duplicates, 1)
        XCTAssertEqual(apostrophe.added, 0)
        XCTAssertEqual(apostrophe.removed, 0)
        XCTAssertFalse(apostrophe.hasChanges)

        let whitespace = VocabularyDictionary.analyzeListDraft(current: ["Foo Bar"], draft: "Foo  Bar\nFoo Bar")
        XCTAssertEqual(whitespace.resolvedTerms, ["Foo Bar"])
        XCTAssertEqual(whitespace.duplicates, 1)
        XCTAssertEqual(whitespace.added, 0)
        XCTAssertEqual(whitespace.removed, 0)
        XCTAssertFalse(whitespace.hasChanges)

        let casing = VocabularyDictionary.analyzeListDraft(current: ["2GIS"], draft: "2gis\n2GIS")
        XCTAssertEqual(casing.resolvedTerms, ["2GIS"])
        XCTAssertEqual(casing.duplicates, 1)
        XCTAssertEqual(casing.added, 0)
        XCTAssertEqual(casing.removed, 0)
        XCTAssertFalse(casing.hasChanges)
    }

    func testAnalyzeListDraftPerformanceFor1500Terms() {
        let latin = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        let cyrillic = Array("АБВГДЕЖЗИКЛМНОПРСТУФХЦЧШЩЭЮЯ")

        func asciiAcronyms(prefix: String, count: Int) -> [String] {
            var result: [String] = []
            result.reserveCapacity(count)
            outer: for a in latin {
                for b in latin {
                    result.append("\(prefix)\(a)\(b)")
                    if result.count == count { break outer }
                }
            }
            return result
        }

        func numericAcronyms(digit: Int, count: Int) -> [String] {
            var result: [String] = []
            result.reserveCapacity(count)
            outer: for a in cyrillic {
                for b in cyrillic {
                    result.append("\(digit)А\(a)\(b)")
                    if result.count == count { break outer }
                }
            }
            return result
        }

        let existing = asciiAcronyms(prefix: "AA", count: 250)
            + numericAcronyms(digit: 2, count: 250)
            + (1...250).map { "Северный Атлас \($0)" }
        let added = asciiAcronyms(prefix: "BA", count: 250)
            + numericAcronyms(digit: 3, count: 250)
            + (1...250).map { "Южный Контур \($0)" }

        let draft = (existing + added).joined(separator: "\n")
        let clock = ContinuousClock()
        var analysis: VocabularyDictionary.ListDraftAnalysis?
        let elapsed = clock.measure {
            analysis = VocabularyDictionary.analyzeListDraft(current: existing, draft: draft)
        }

        XCTAssertLessThan(elapsed, .milliseconds(250))
        XCTAssertEqual(analysis?.resolvedTerms.count, 1500)
        XCTAssertEqual(analysis?.added, 750)
        XCTAssertEqual(analysis?.removed, 0)
        XCTAssertEqual(analysis?.duplicates, 0)
        XCTAssertEqual(analysis?.invalidTerms, [])
        XCTAssertEqual(analysis?.hasChanges, true)
    }

    private func referenceAnalyzeListDraft(current: [String], draft: String) -> VocabularyDictionary.ListDraftAnalysis {
        let separators = CharacterSet(charactersIn: ",;\r\n")
        let existingExact = Set(current)
        var resolved: [String] = []
        var seenCanonical = ""
        var seenExact: Set<String> = []
        var invalid: [String] = []
        var dupes = 0

        for part in draft.components(separatedBy: separators) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard let validated = try? VocabularyDictionary.validatedText(trimmed) else {
                invalid.append(trimmed)
                continue
            }
            if existingExact.contains(validated) {
                let key = validated.lowercased()
                if seenExact.insert(key).inserted {
                    resolved.append(validated)
                    seenCanonical = seenCanonical.isEmpty ? validated : seenCanonical + "\n" + validated
                } else {
                    dupes += 1
                }
            } else {
                let step = VocabularyDictionary.preview(validated, vocabulary: seenCanonical)
                if let addedTerm = step.additions.first {
                    let key = addedTerm.lowercased()
                    if seenExact.insert(key).inserted {
                        resolved.append(addedTerm)
                        seenCanonical = step.vocabulary
                    } else {
                        dupes += 1
                    }
                } else if !step.duplicates.isEmpty {
                    dupes += 1
                } else {
                    invalid.append(validated)
                }
            }
        }

        let currentSet = Set(current)
        let nextSet = Set(resolved)
        let added = nextSet.subtracting(currentSet).count
        let removed = currentSet.subtracting(nextSet).count
        let hasChanges = currentSet != nextSet || !invalid.isEmpty
        return VocabularyDictionary.ListDraftAnalysis(
            resolvedTerms: resolved,
            invalidTerms: invalid,
            added: added,
            removed: removed,
            duplicates: dupes,
            hasChanges: hasChanges
        )
    }

    func testLearnedTermHintsRecordPruneRebindCapAndPersistInPreferences() throws {
        let vocab = "E-COM\nHRBP\nСбер\nЕком"
        var hints = LearnedTermHints.recording(
            observed: ["Якомовское", "якомовское", "Яковом", "при", "Сбер"],
            as: "E-COM",
            vocabulary: vocab,
            in: [:]
        )
        XCTAssertEqual(hints["E-COM"], ["Якомовское", "Яковом"])

        // Acronym apostrophe endings strip to base observed spelling.
        hints = LearnedTermHints.recording(
            observed: ["HRPP'ом", "HRPP"],
            as: "HRBP",
            vocabulary: vocab,
            in: hints
        )
        XCTAssertEqual(hints["HRBP"], ["HRPP"])

        // Regular Cyrillic inflections of the target itself are not stored as misrecognitions.
        hints = LearnedTermHints.recording(
            observed: ["Сбером", "Сберу"],
            as: "Сбер",
            vocabulary: vocab,
            in: hints
        )
        XCTAssertNil(hints["Сбер"])

        // Re-binding an observed spelling moves it cleanly to the new target.
        hints = LearnedTermHints.recording(observed: ["Яком"], as: "Еком", vocabulary: vocab, in: hints)
        XCTAssertEqual(hints["Еком"], ["Яком"])
        hints = LearnedTermHints.recording(observed: ["Яком"], as: "E-COM", vocabulary: vocab, in: hints)
        XCTAssertNil(hints["Еком"])
        XCTAssertEqual(hints["E-COM"], ["Якомовское", "Яковом", "Яком"])

        // Deleting a term from vocabulary prunes its learned hints.
        let pruned = LearnedTermHints.pruned(hints, vocabulary: "HRBP\nСбер")
        XCTAssertNil(pruned["E-COM"])
        XCTAssertEqual(pruned["HRBP"], ["HRPP"])

        // Per-term cap enforced cleanly.
        let many = (1...25).map { "Ошибко\($0)xyz" }
        let capped = LearnedTermHints.recording(observed: many, as: "E-COM", vocabulary: vocab, in: [:])
        XCTAssertEqual(capped["E-COM"]?.count, LearnedTermHints.maxHintsPerTerm)

        // Preferences Codable round-trip + backward compatibility when key is absent.
        var prefs = Preferences()
        prefs.learnedTermHints = hints
        let data = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(Preferences.self, from: data)
        XCTAssertEqual(decoded.learnedTermHints, hints)

        let legacy = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        XCTAssertTrue(legacy.learnedTermHints.isEmpty)
    }
}
