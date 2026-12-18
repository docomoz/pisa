import XCTest
@testable import PisaCore

final class EnglishRecognitionTests: XCTestCase {
    func testMeetingLanguageCodableBackwardsCompatibility() throws {
        // Legacy Preferences JSON without meetingLanguage defaults to .russian
        let legacyPrefs = Data(#"{"schemaVersion":1,"automaticRecording":true,"mcpEnabled":false,"mcpAccessVersion":2,"vocabulary":"","keepAudio":true}"#.utf8)
        let decodedPrefs = try JSONDecoder().decode(Preferences.self, from: legacyPrefs)
        XCTAssertEqual(decodedPrefs.meetingLanguage, .russian)

        var englishPrefs = Preferences()
        englishPrefs.meetingLanguage = .english
        let encodedPrefs = try JSONEncoder().encode(englishPrefs)
        let roundTrippedPrefs = try JSONDecoder().decode(Preferences.self, from: encodedPrefs)
        XCTAssertEqual(roundTrippedPrefs.meetingLanguage, .english)

        // Meeting language round-trip and nil default for legacy meetings
        var meeting = Meeting(title: "Weekly Sync", source: "Zoom")
        XCTAssertNil(meeting.language)
        meeting.language = .english
        let encodedMeeting = try JSONEncoder().encode(meeting)
        let decodedMeeting = try JSONDecoder().decode(Meeting.self, from: encodedMeeting)
        XCTAssertEqual(decodedMeeting.language, .english)
    }

    func testCleanEnglishNeedsNoVerificationAndPreservesBackchannels() {
        let vocab = EnglishVocabulary("ClickHouse\nPostgreSQL\nСбер\n2ГИС")
        let text = "Yeah, okay, uh-huh, sorry — we'll ship the release tomorrow at 75% for $37."
        XCTAssertNil(EnglishRecognition.verificationPlan(primaryText: text, duration: 4.0, vocabulary: vocab))

        let normalized = EnglishRecognition.normalize(text, vocabulary: vocab)
        XCTAssertEqual(normalized, text)
        XCTAssertFalse(EnglishRecognition.containsNonEnglishScript(normalized))
    }

    func testVerificationPlanDetectsScriptHallucinationsBoilerplateAndDictionaryNearMiss() {
        let vocab = EnglishVocabulary(
            "ClickHouse\nKubernetes\nApple Silicon\nСбер",
            learnedHints: ["ClickHouse": ["clichouse"]]
        )

        // Cyrillic hallucination on English track -> unprompted English reread
        let cyrPlan = EnglishRecognition.verificationPlan(primaryText: "Привет мир", duration: 2.0, vocabulary: vocab)
        XCTAssertEqual(cyrPlan, .init(reason: .nonEnglishScript, promptContext: ""))

        // Subtitle credit boilerplate -> unprompted reread
        let creditPlan = EnglishRecognition.verificationPlan(primaryText: "Thanks for watching!", duration: 1.5, vocabulary: vocab)
        XCTAssertEqual(creditPlan, .init(reason: .emptyOrBoilerplate, promptContext: ""))

        // Repetition loop -> unprompted reread
        let loopPlan = EnglishRecognition.verificationPlan(primaryText: "the the the the", duration: 2.0, vocabulary: vocab)
        XCTAssertEqual(loopPlan, .init(reason: .emptyOrBoilerplate, promptContext: ""))

        // Genuine short "Thank you." is NOT boilerplate
        XCTAssertNil(EnglishRecognition.verificationPlan(primaryText: "Thank you.", duration: 1.0, vocabulary: vocab))

        // Empty output on long speech -> unprompted reread; tiny <0.6s -> ignored
        XCTAssertEqual(
            EnglishRecognition.verificationPlan(primaryText: "   ", duration: 1.2, vocabulary: vocab),
            .init(reason: .emptyOrBoilerplate, promptContext: "")
        )
        XCTAssertNil(EnglishRecognition.verificationPlan(primaryText: "", duration: 0.3, vocabulary: vocab))

        // Dictionary near-miss & learned hint trigger bounded prompt
        let nearPlan = EnglishRecognition.verificationPlan(
            primaryText: "We migrated from clichouse to kubernetis last week.",
            duration: 3.5,
            vocabulary: vocab
        )
        guard case .dictionaryNearMiss(let terms) = nearPlan?.reason else {
            return XCTFail("Expected dictionaryNearMiss plan, got \(String(describing: nearPlan))")
        }
        XCTAssertTrue(terms.contains("ClickHouse"))
        XCTAssertTrue(terms.contains("Kubernetes"))
        XCTAssertFalse(terms.contains("Сбер"))

        // Two-word split near-miss ("PostGur SQL" -> "PostgreSQL") triggers verification,
        // while exact compound split ("test flight" -> "TestFlight") does NOT waste a verifier call.
        let compoundVocab = EnglishVocabulary("PostgreSQL\nTestFlight\nClickHouse")
        XCTAssertNil(
            EnglishRecognition.verificationPlan(
                primaryText: "Can we check the test flight build and click house?",
                duration: 3.0,
                vocabulary: compoundVocab
            )
        )
        let splitNearPlan = EnglishRecognition.verificationPlan(
            primaryText: "Sorry I missed the standup, can we double check the test flight build and PostGur SQL queries before we merge?",
            duration: 6.5,
            vocabulary: compoundVocab
        )
        XCTAssertEqual(splitNearPlan, .init(reason: .dictionaryNearMiss(["PostgreSQL"]), promptContext: "PostgreSQL"))
    }

    func testCandidateSelectionGuardsAgainstHallucinationsAndAcceptsFaithfulFixes() {
        let vocab = EnglishVocabulary("ClickHouse\nKubernetes")

        // Non-English primary replaced by clean English verifier output
        let fixedScript = EnglishRecognition.chooseCandidate(
            primary: "Привет всем",
            verified: "Let's check the metrics.",
            verifiedLanguage: "English",
            reason: .nonEnglishScript,
            vocabulary: vocab
        )
        XCTAssertEqual(fixedScript, "Let's check the metrics.")

        // Boilerplate dropped when verifier also returns boilerplate
        let droppedBoilerplate = EnglishRecognition.chooseCandidate(
            primary: "Thanks for watching",
            verified: "Please subscribe",
            verifiedLanguage: "English",
            reason: .emptyOrBoilerplate,
            vocabulary: vocab
        )
        XCTAssertEqual(droppedBoilerplate, "")

        // Faithful dictionary near-miss fix is accepted
        let acceptedFix = EnglishRecognition.chooseCandidate(
            primary: "We deployed clickhose on kubernetis yesterday.",
            verified: "We deployed ClickHouse on Kubernetes yesterday.",
            verifiedLanguage: "English",
            reason: .dictionaryNearMiss(["ClickHouse", "Kubernetes"]),
            vocabulary: vocab
        )
        XCTAssertEqual(acceptedFix, "We deployed ClickHouse on Kubernetes yesterday.")

        // Unrelated hallucination or severe truncation from verifier is rejected
        let rejectedHallucination = EnglishRecognition.chooseCandidate(
            primary: "We deployed clickhose on kubernetis yesterday afternoon.",
            verified: "ClickHouse.",
            verifiedLanguage: "English",
            reason: .dictionaryNearMiss(["ClickHouse", "Kubernetes"]),
            vocabulary: vocab
        )
        XCTAssertEqual(rejectedHallucination, "We deployed clickhose on kubernetis yesterday afternoon.")
    }

    func testNormalizationAppliesExactDictionaryCasingAndFixesPunctuationSpacing() {
        let vocab = EnglishVocabulary("PostgreSQL\nClickHouse\nApple Silicon\nOpenAI\nTestFlight\ninto\n2ГИС")
        let input = "  We moved postgresql , open ai , and apple silicon   to click house ! Check test flight in to tomorrow . Wait ... don't forget it's 1.5x faster . "
        let output = EnglishRecognition.normalize(input, vocabulary: vocab)
        XCTAssertEqual(output, "We moved PostgreSQL, OpenAI, and Apple Silicon to ClickHouse! Check TestFlight in to tomorrow. Wait ... don't forget it's 1.5x faster.")
    }

    func testEnglishProfileScalesLinearlyForTwoHourMeetingAndLargeDictionary() {
        let terms = (0..<300).map { i in
            i % 3 == 0 ? "СберТермин\(i)" : "ProductService\(i)"
        }.joined(separator: "\n")
        let vocab = EnglishVocabulary(terms + "\nClickHouse\nPostgreSQL\nApple Silicon")

        let sampleTexts = [
            "Yeah, we shipped the update on Apple Silicon and cut latency by 40%.",
            "Let's check postgresql queries before we merge the branch.",
            "Okay, sounds good — I'll follow up with the team tomorrow morning.",
            "Can we double-check clickhouse retention after the release?"
        ]

        let started = ProcessInfo.processInfo.systemUptime
        var processed = 0
        for i in 0..<1600 {
            let raw = sampleTexts[i % sampleTexts.count]
            _ = EnglishRecognition.verificationPlan(primaryText: raw, duration: 4.5, vocabulary: vocab)
            let out = EnglishRecognition.normalize(raw, vocabulary: vocab)
            if !out.isEmpty { processed += 1 }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        XCTAssertEqual(processed, 1600)
        XCTAssertLessThan(elapsed, 1.5, "English 1600-segment pass took \(elapsed)s")
    }
}
