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
}
