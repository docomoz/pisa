import XCTest
@testable import PisaCore

final class RussianRecognitionGlossarySpanTests: XCTestCase {
    func testSpanMatchClassificationPreservesPerTermConflictsForBothTermKinds() {
        for (target, spelling, other, otherSpelling) in [
            ("2ГИС", "2GIS’е", "7АБВ", "7АБВ"),
            ("Ёлка", "елка", "YClients", "YClients"),
        ] {
            let terms = [target, other]
            assertSpan("старый текст", "другой текст", terms: terms, expected: .none)
            assertSpan(spelling, "другой текст", terms: terms, expected: .one(target))
            assertSpan("старый текст", otherSpelling, terms: terms, expected: .one(other))
            assertSpan(spelling, otherSpelling, terms: terms, expected: .multiple)
            assertSpan("\(spelling) и \(otherSpelling)", "другой текст", terms: terms, expected: .multiple)
            assertSpan(spelling, spelling, terms: [target, other, target], expected: .one(target))
        }
        assertSpan("2GIS’е", "", terms: ["2ГИС", "2GIS"], expected: .multiple)
        assertSpan("елка", "", terms: ["Ёлка", "елка"], expected: .multiple)
    }

    func testCatch22RepairRejectsAnotherGlossaryTermInEitherAcousticSpan() {
        for (original, heard, candidate, target, competingTerm) in [
            ("Мы открыли 2 гидро на нашей карте.", "мы открыли два гид на нашей карте",
             "Мы открыли 2ГИС на нашей карте.", "2ГИС", "гид"),
            ("Мы подключили интеграцию White Lions для салона.", "мы подключили интеграцию вайт лайнс для салона",
             "Мы подключили интеграцию YClients для салона.", "YClients", "Lions"),
        ] {
            XCTAssertTrue(RussianRecognition.canRevise(original: original, corroboration: heard, hypothesis: heard,
                vocabulary: target, dictionaryCorroboration: heard))
            XCTAssertEqual(RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
                hypothesis: heard, vocabulary: target), candidate)
            XCTAssertNil(RussianRecognition.generalDictionaryRepair(original: original, candidate: candidate,
                hypothesis: heard, vocabulary: "\(target), \(competingTerm)"))
        }
    }

    func testPrecomputedPhoneticChecksMatchBaselineDecisions() {
        enum Acceptance {
            case always, ifCommonAllowed, never

            func accepts(requireNonCommon: Bool) -> Bool {
                self == .always || (self == .ifCommonAllowed && !requireNonCommon)
            }
        }
        // Expected decisions from the non-precomputed matcher at 52ca126.
        let fixtures: [(term: String, vocabulary: [String], readings: [(String, Acceptance)])] = [
            ("YClients", ["YClients"], [
                ("White Lions", .always), ("вайт лайнс", .always), ("White-Lions", .always),
                ("white lyons", .always), ("клиенты", .ifCommonAllowed), ("YClients", .always),
                ("Airtable", .never), ("7BLAA", .never),
            ]),
            ("YClients", ["YClients", "White Lions", "Лайнс"], [
                ("White Lions", .always), ("вайт лайнс", .always), ("White-Lions", .always),
                ("Лайнс", .never), ("вайтлайнс", .always), ("клиенты", .ifCommonAllowed),
            ]),
            ("Маптех", ["Маптех"], [
                ("Моптех", .always), ("Маптех", .always), ("маптехом", .always),
                ("моптехом", .always), ("мостик", .ifCommonAllowed), ("мап-тех", .always),
            ]),
            ("Маптех", ["Маптех", "Моптех", "Моптехом"], [
                ("Моптех", .never), ("Маптех", .always), ("маптехом", .always),
                ("моптехом", .never), ("мостик", .ifCommonAllowed), ("мап-тех", .always),
            ]),
            ("Сбер", ["Сбер"], [
                ("Сбер", .always), ("сбером", .always), ("сбор", .ifCommonAllowed),
                ("Сбир", .ifCommonAllowed), ("бор", .never), ("с бер", .never), ("сбережения", .never),
            ]),
            ("2ГИС", ["2ГИС"], [
                ("2GIS’е", .never), ("2GS'е", .never), ("2 гидро", .never), ("два гид", .never),
                ("2ГИС", .never), ("тугис", .never), ("5ГИС", .never), ("2 года", .never),
            ]),
            ("AMPP", ["AMPP"], [
                ("AMP", .never), ("AMPP", .never), ("ам пэ пэ", .never), ("ампепе", .never),
                ("А М П П", .never), ("с AMPP", .never), ("mp4", .never),
            ]),
            ("Ёлка", [], [
                ("ёлка", .never), ("елка", .never), ("елку", .never), ("елка́", .never),
                ("ёлочка", .never), ("юлка", .never), ("Белка", .never),
            ]),
        ]
        for (term, vocabulary, readings) in fixtures {
            let forms = RecognitionContext.explicitFormIndex(for: vocabulary)
            let termSkeletons = RecognitionContext.vocabularyTermSkeletons(for: term)
            for (heard, expected) in readings {
                let heardSkeletons = RecognitionContext.nearMissSkeletons(for: heard)
                for requireNonCommon in [false, true] {
                    XCTAssertEqual(RecognitionContext.isVocabularyPhoneticMatch(heard, term: term,
                        requireNonCommon: requireNonCommon, formIndex: forms,
                        termSkeletons: termSkeletons, candidateSkeletons: heardSkeletons),
                        expected.accepts(requireNonCommon: requireNonCommon),
                        "\(term) / \(heard) / \(vocabulary) / requireNonCommon=\(requireNonCommon)")
                }
            }
        }
    }

    private func assertSpan(_ original: String, _ heard: String, terms: [String],
                            expected: RussianRecognition.GlossarySpanMatches,
                            file: StaticString = #filePath, line: UInt = #line) {
        let matches = RussianRecognition.glossarySpanMatches(originalForm: original, heardForm: heard, allTerms: terms)
        XCTAssertEqual(matches, expected, file: file, line: line)
        for term in Set(terms + ["UnlistedTerm"]) {
            let oldAllows = !terms.contains { other in
                other != term && (RecognitionVocabulary.contains(other, in: original)
                    || RecognitionVocabulary.contains(other, in: heard))
            }
            XCTAssertEqual(matches.allows(term), oldAllows, term, file: file, line: line)
        }
    }
}
