import XCTest
@testable import PisaCore

final class TranscriptSearchNavigationTests: XCTestCase {
    func testSnippetAtStartKeepsTheBeginning() throws {
        let text = "Релиз завтра. " + String(repeating: "Дальнейшие планы. ", count: 10)
        let snippet = try makeSnippet(text)

        XCTAssertTrue(snippet.hasPrefix("Релиз завтра."))
        XCTAssertTrue(snippet.hasSuffix("…"))
        XCTAssertLessThanOrEqual(snippet.count, 100)
    }

    func testSnippetInMiddleKeepsContextOnBothSides() throws {
        let text = String(repeating: "Долгое обсуждение. ", count: 10)
            + "Затем релиз завтра. " + String(repeating: "Дальнейшие планы. ", count: 10)
        let snippet = try makeSnippet(text)

        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.contains("Затем релиз завтра."))
        XCTAssertTrue(snippet.hasSuffix("…"))
        XCTAssertLessThanOrEqual(snippet.count, 100)
    }

    func testSnippetAtEndKeepsTheEnding() throws {
        let text = String(repeating: "Долгое обсуждение. ", count: 10) + "Затем релиз завтра."
        let snippet = try makeSnippet(text)

        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertTrue(snippet.hasSuffix("Затем релиз завтра."))
        let match = try XCTUnwrap(snippet.range(of: "релиз"))
        XCTAssertLessThanOrEqual(snippet.distance(from: snippet.startIndex, to: match.lowerBound), 30)
    }

    func testShortSnippetPreservesOriginalSpellingAndEmoji() throws {
        let text = "👩🏽‍💻 Принесём Ёлку"
        let snippet = try XCTUnwrap(TranscriptSearchNavigation.snippet(in: [segment(text)], query: "  ЕЛКУ "))

        XCTAssertEqual(snippet.text, text)
        XCTAssertEqual(transcriptSearchRanges(in: snippet.text, query: "елку").first?.location,
                       ("👩🏽‍💻 Принесём " as NSString).length)
        XCTAssertTrue(transcriptSearchRanges(in: "май", query: "маи").isEmpty)
    }

    func testSnippetFlattensLineBreaks() throws {
        let snippet = try makeSnippet("Сверим сроки.\nПотом релиз.")
        XCTAssertEqual(snippet, "Сверим сроки. Потом релиз.")
    }

    func testLateMatchStaysNearTheStartOfAnUnderLimitSnippet() throws {
        let snippet = try makeSnippet("Долго обсуждали подробности и только потом утвердили релиз.")
        let match = try XCTUnwrap(snippet.range(of: "релиз"))
        XCTAssertTrue(snippet.hasPrefix("…"))
        XCTAssertLessThanOrEqual(snippet.distance(from: snippet.startIndex, to: match.lowerBound), 30)
    }

    func testSnippetCountsOccurrencesAndMatchingTurns() throws {
        let segments = [segment("Релиз, затем ещё один релиз"), segment("Релиз завтра"), segment("Завтра", speaker: "Релиз")]
        let snippet = try XCTUnwrap(TranscriptSearchNavigation.snippet(in: segments, query: "релиз"))
        let navigation = TranscriptSearchNavigation(segments: segments, query: "релиз")

        XCTAssertEqual(snippet.text, segments[0].text)
        XCTAssertEqual(snippet.segmentCount, navigation.count)
        XCTAssertEqual(snippet.segmentCount, 3)
        XCTAssertEqual(snippet.occurrenceCount, 4)

        let speakerOnly = try XCTUnwrap(TranscriptSearchNavigation.snippet(in: [segments[2]], query: "релиз"))
        XCTAssertEqual(speakerOnly.text, "Релиз: Завтра")
        XCTAssertEqual(speakerOnly.segmentCount, 1)
        XCTAssertEqual(speakerOnly.occurrenceCount, 1)
    }

    func testNavigationIndexesTurnsInTranscriptOrderAndWraps() {
        let first = segment("Релиз релиз")
        let second = segment("РЕЛИЗ")
        let speaker = segment("Завтра", speaker: "Релиз")
        let navigation = TranscriptSearchNavigation(
            segments: [first, segment("Контекст"), second, speaker], query: "релиз")

        XCTAssertEqual(navigation.segmentIDs, [first.id, second.id, speaker.id])
        XCTAssertEqual(navigation.count, 3)
        XCTAssertEqual(navigation.nextIndex(after: nil), 0)
        XCTAssertEqual(navigation.nextIndex(after: 0), 1)
        XCTAssertEqual(navigation.nextIndex(after: 2), 0)
        XCTAssertEqual(navigation.previousIndex(before: nil), 2)
        XCTAssertEqual(navigation.previousIndex(before: 0), 2)
        XCTAssertEqual(navigation.previousIndex(before: 2), 1)
    }

    func testNoHitsForEmptyOrMissingQueries() {
        let segments = [segment("Релиз")]
        for query in ["", " \t\n", "бюджет"] {
            let navigation = TranscriptSearchNavigation(segments: segments, query: query)
            XCTAssertTrue(navigation.segmentIDs.isEmpty)
            XCTAssertNil(navigation.nextIndex(after: nil))
            XCTAssertNil(navigation.previousIndex(before: nil))
            XCTAssertNil(TranscriptSearchNavigation.snippet(in: segments, query: query))
        }
    }

    func testLibraryReportsSnippetsOnlyForTranscriptMatches() async {
        var transcript = Meeting(title: "План", source: "")
        transcript.segments = [segment("Принесём ёлку")]
        let title = Meeting(title: "Ёлку привезли", source: "")
        let index = LibrarySearchIndex()
        index.replace([transcript, title])

        let base: LibrarySearchIndex.Results = await withCheckedContinuation { continuation in
            index.searchWithSnippets("ЁЛКУ") { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(base.meetingIDs, [transcript.id, title.id])
        XCTAssertEqual(base.snippets[transcript.id]?.text, "Принесём ёлку")
        XCTAssertNil(base.snippets[title.id])

        let folded: LibrarySearchIndex.Results = await withCheckedContinuation { continuation in
            index.searchWithSnippets("елку") { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(folded.meetingIDs.contains(transcript.id))
        XCTAssertEqual(folded.snippets[transcript.id]?.text, "Принесём ёлку")
    }

    func testNavigationAndSnippetStayConsistentForSpeakerAndTypographicQueries() throws {
        let speakerSegments = [
            segment("Обсудили план", speaker: "Иван Петров"),
            segment("Пётр и\u{00a0}Мария согласовали", speaker: "Анна"),
            segment("Детали позже", speaker: "Иван Петров")
        ]
        let speakerNav = TranscriptSearchNavigation(segments: speakerSegments, query: "Иван Петров")
        let speakerSnippet = try XCTUnwrap(TranscriptSearchNavigation.snippet(in: speakerSegments, query: "Иван Петров"))
        XCTAssertEqual(speakerNav.count, 2)
        XCTAssertEqual(speakerSnippet.segmentCount, speakerNav.count)
        XCTAssertEqual(speakerSnippet.text, "Иван Петров: Обсудили план")

        let typographicSegments = [
            segment("Встреча в офисе — «Релиз завтра», скидка 75 %"),
            segment("Скидка 75% только в офисе — «Релиз завтра»")
        ]
        for query in ["в\u{00a0}офисе — «Релиз", "75%", "75 %"] {
            let nav = TranscriptSearchNavigation(segments: typographicSegments, query: query)
            let snippet = try XCTUnwrap(TranscriptSearchNavigation.snippet(in: typographicSegments, query: query))
            XCTAssertEqual(nav.count, 2)
            XCTAssertEqual(snippet.segmentCount, nav.count)
        }
    }

    private func makeSnippet(_ text: String) throws -> String {
        try XCTUnwrap(TranscriptSearchNavigation.snippet(in: [segment(text)], query: "релиз")).text
    }

    private func segment(_ text: String, speaker: String = "Анна") -> TranscriptSegment {
        TranscriptSegment(start: 0, end: 1, speaker: speaker, text: text)
    }
}
