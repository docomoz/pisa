import XCTest
@testable import PisaCore

final class BrandMoodCatalogTests: XCTestCase {
    func testContextUsesNightWindowAndTranscribingOverridesIt() {
        XCTAssertEqual(BrandMoodContext.local(isTranscribing: false, hour: 23), .night)
        XCTAssertEqual(BrandMoodContext.local(isTranscribing: false, hour: 4), .night)
        XCTAssertEqual(BrandMoodContext.local(isTranscribing: false, hour: 5), .ordinary)
        XCTAssertEqual(BrandMoodContext.local(isTranscribing: false, hour: 14), .ordinary)
        XCTAssertEqual(BrandMoodContext.local(isTranscribing: true, hour: 2), .transcribing)
    }

    func testNextMoodDoesNotRepeatPhraseOrEmojiAndPoolsRemainVaried() {
        let current = BrandMood(phrase: "не спит", emoji: "🌙")
        let next = BrandMoodCatalog.mood(context: .night, excluding: current) { $0.first }
        XCTAssertNotEqual(next.phrase, current.phrase)
        XCTAssertNotEqual(next.emoji, current.emoji)
        XCTAssertTrue(BrandMoodCatalog.phrases(for: .night).contains("не спит"))
        XCTAssertTrue(BrandMoodCatalog.phrases(for: .transcribing).contains("слушает внимательно"))
        XCTAssertGreaterThan(BrandMoodCatalog.phrases(for: .night).count, 2)
        XCTAssertGreaterThan(BrandMoodCatalog.phrases(for: .transcribing).count, 2)
        XCTAssertGreaterThan(BrandMoodCatalog.phrases(for: .ordinary).count, 2)
    }

    func testAppStoreMoodsUseNeutralCatalogWhileDMGKeepsPlayfulPhrases() {
        let dmgRU = BrandMoodCatalog.phrases(for: .ordinary, language: .russian, appStore: false)
        XCTAssertTrue(dmgRU.contains("приподнятая"))
        XCTAssertTrue(dmgRU.contains("в полный рост"))

        let masRU = BrandMoodCatalog.phrases(for: .ordinary, language: .russian, appStore: true)
        let masEN = BrandMoodCatalog.phrases(for: .ordinary, language: .english, appStore: true)
        XCTAssertGreaterThan(masRU.count, 2)
        XCTAssertGreaterThan(masEN.count, 2)
        XCTAssertTrue(masRU.contains("готова к встрече"))
        XCTAssertTrue(masEN.contains("ready for your call"))

        let excludedInMAS = ["приподнятая", "в полный рост", "дышит полной грудью", "во всей красе", "радует глаз", "в прекрасной форме", "просто прелесть"]
        for phrase in excludedInMAS {
            XCTAssertFalse(masRU.contains(phrase), "App Store RU moods must not include '\(phrase)'")
        }
    }
}
