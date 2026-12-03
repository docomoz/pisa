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
}
