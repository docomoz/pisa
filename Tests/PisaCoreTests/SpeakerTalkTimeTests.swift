import XCTest
@testable import PisaCore

final class SpeakerTalkTimeTests: XCTestCase {
    func testCountsTurnsAndUsesOnlyNamedSpeechForShares() {
        let stats = SpeakerTalkTime.calculate(in: [
            segment("Зоя", 0, 10),
            segment("Я", 10, 70),
            segment("Зоя", 70, 89),
            segment("Я", 89, 100),
            segment(TranscriptSegment.unidentifiedSpeaker, 100, 160),
        ])

        XCTAssertEqual(stats.map(\.speaker), ["Я", "Зоя"])
        XCTAssertEqual(stats.map(\.seconds), [71, 29])
        XCTAssertEqual(stats.map(\.segmentCount), [2, 2])
        XCTAssertEqual(stats[0].share, 0.71, accuracy: 0.000001)
        XCTAssertEqual(stats[1].share, 0.29, accuracy: 0.000001)
        XCTAssertEqual(stats.reduce(0) { $0 + $1.share }, 1, accuracy: 0.000001)
        XCTAssertEqual(stats[1].percentageLabel, "29%")
    }

    func testZeroAndReversedIntervalsCountAsTurnsWithoutAddingTime() {
        let stats = SpeakerTalkTime.calculate(in: [
            segment("Зоя", 4, 3),
            segment("Анна", 5, 5),
            segment("Зоя", 6, 6),
        ])

        XCTAssertEqual(stats.map(\.speaker), ["Анна", "Зоя"])
        XCTAssertEqual(stats.map(\.seconds), [0, 0])
        XCTAssertEqual(stats.map(\.segmentCount), [1, 2])
        XCTAssertEqual(stats.map(\.share), [0, 0])
        XCTAssertEqual(stats.map(\.percentageLabel), ["0%", "0%"])
        XCTAssertEqual(stats.map(\.durationLabel), ["0\u{00A0}с", "0\u{00A0}с"])
    }

    func testEmptyAndUnidentifiedOnlyTranscriptsHaveNoParticipants() {
        XCTAssertTrue(SpeakerTalkTime.calculate(in: []).isEmpty)
        XCTAssertTrue(SpeakerTalkTime.calculate(in: [
            segment(TranscriptSegment.unidentifiedSpeaker, 0, 10),
        ]).isEmpty)
    }

    func testSortsByDurationThenNameAndHonorsAnExplicitOrder() {
        let segments = [segment("Зоя", 0, 15), segment("Анна", 15, 30), segment("Я", 30, 65)]

        XCTAssertEqual(SpeakerTalkTime.calculate(in: segments).map(\.speaker), ["Я", "Анна", "Зоя"])
        XCTAssertEqual(SpeakerTalkTime.calculate(in: segments, preferredOrder: ["Зоя", "Денис", "Зоя"]).map(\.speaker),
                       ["Зоя", "Я", "Анна"])
    }

    func testFormatsCompactedSpeechDurations() {
        let stats = SpeakerTalkTime.calculate(in: [
            segment("Часы и минуты", 0, 3_900),
            segment("Час", 0, 3_600),
            segment("Минуты", 0, 871),
            segment("Минута", 0, 60),
            segment("Секунды", 0, 45.9),
        ])

        XCTAssertEqual(stats.map(\.durationLabel), [
            "1\u{00A0}ч\u{00A0}5\u{00A0}мин", "1\u{00A0}ч", "14\u{00A0}мин", "1\u{00A0}мин", "45\u{00A0}с",
        ])
    }

    func testFilteringKeepsTranscriptOrderAndCombinesSelectionWithSearch() {
        let first = segment("Зоя", 0, 3, "Сроки")
        let second = segment("Я", 3, 5, "Решение")
        let third = segment("Зоя", 5, 7, "Решение")
        let other = segment(TranscriptSegment.unidentifiedSpeaker, 7, 9, "Решение")
        let segments = [first, second, third, other]
        let matchesSearch: (TranscriptSegment) -> Bool = { $0.text.contains("Решение") }

        XCTAssertEqual(SpeakerTalkTime.filter(segments, selectedSpeakers: []), segments)
        XCTAssertEqual(SpeakerTalkTime.filter(segments, selectedSpeakers: ["Зоя"]), [first, third])
        XCTAssertEqual(SpeakerTalkTime.filter(segments, selectedSpeakers: ["Я", "Зоя"]), [first, second, third])
        XCTAssertEqual(SpeakerTalkTime.filter(segments, selectedSpeakers: [], matching: matchesSearch), [second, third, other])
        XCTAssertEqual(SpeakerTalkTime.filter(segments, selectedSpeakers: ["Зоя"], matching: matchesSearch), [third])
        XCTAssertTrue(SpeakerTalkTime.filter(segments, selectedSpeakers: ["Анна"], matching: matchesSearch).isEmpty)
    }

    private func segment(_ speaker: String, _ start: Double, _ end: Double, _ text: String = "") -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, speaker: speaker, text: text)
    }
}
