import XCTest
@testable import PisaCore

final class TranscriptLinkTests: XCTestCase {
    func testRoundTripAndExactResolution() throws {
        var meeting = Meeting(title: "Встреча", source: "test")
        let segment = TranscriptSegment(start: 10, end: 15, speaker: "Я", text: "Привет")
        meeting.segments = [segment]
        let link = try XCTUnwrap(TranscriptLink(meetingID: meeting.id, segmentID: segment.id, time: 10.25))
        XCTAssertEqual(link.url.scheme, "pisa")
        let parsed = try XCTUnwrap(TranscriptLink(url: link.url))
        XCTAssertEqual(parsed, link)
        XCTAssertEqual(parsed.resolve(in: meeting)?.segment.id, segment.id)
        XCTAssertEqual(parsed.resolve(in: meeting)?.isApproximate, false)
    }

    func testFallbackAndDeletedMeeting() throws {
        var meeting = Meeting(title: "Встреча", source: "test")
        let first = TranscriptSegment(start: 0, end: 5, speaker: "Я", text: "Первый")
        let second = TranscriptSegment(start: 10, end: 15, speaker: "Я", text: "Второй")
        meeting.segments = [first, second]
        let link = try XCTUnwrap(TranscriptLink(meetingID: meeting.id, segmentID: UUID(), time: 12))
        XCTAssertEqual(link.resolve(in: meeting)?.segment.id, second.id)
        XCTAssertEqual(link.resolve(in: meeting)?.isApproximate, true)
        meeting.deletedAt = Date()
        XCTAssertNil(link.resolve(in: meeting))
    }

    func testFallbackPrefersSegmentStartingAtSharedBoundary() throws {
        var meeting = Meeting(title: "Встреча", source: "test")
        let earlier = TranscriptSegment(start: 19, end: 20, speaker: "Я", text: "Раньше")
        let target = TranscriptSegment(start: 20, end: 21, speaker: "Я", text: "Нужная")
        let invalid = TranscriptSegment(start: .nan, end: 21, speaker: "Я", text: "Некорректная")
        meeting.segments = [invalid, earlier, target]
        let link = try XCTUnwrap(TranscriptLink(meetingID: meeting.id, segmentID: UUID(), time: 20))
        XCTAssertEqual(link.resolve(in: meeting)?.segment.id, target.id)
        XCTAssertEqual(link.resolve(in: meeting)?.isApproximate, true)
    }

    func testRejectsMalformedURLs() throws {
        let meeting = UUID().uuidString, segment = UUID().uuidString
        for raw in [
            "pisya://meeting/\(meeting)?segment=\(segment)&time=1",
            "file://meeting/\(meeting)?segment=\(segment)&time=1",
            "pisa://other/\(meeting)?segment=\(segment)&time=1",
            "pisa://meeting/../\(meeting)?segment=\(segment)&time=1",
            "pisa://meeting/\(meeting)?segment=\(segment)&time=-1",
            "pisa://meeting/\(meeting)?segment=\(segment)&time=nan",
            "pisa://meeting/\(meeting)?segment=\(segment)&time=1&time=2",
            "pisa://meeting/\(meeting)?segment=\(segment)&time=1&path=/tmp",
            "pisa://user@meeting/\(meeting)?segment=\(segment)&time=1",
            "pisa://meeting/\(meeting)?segment=\(segment)&time=1#x"
        ] {
            XCTAssertNil(TranscriptLink(url: try XCTUnwrap(URL(string: raw))), raw)
        }
        XCTAssertNil(TranscriptLink(meetingID: UUID(), segmentID: UUID(), time: .infinity))
    }
}

final class SegmentAudioRangeTests: XCTestCase {
    func testRangeUsesTrackOffsetAndClampsToAvailableAudio() {
        let range = SegmentAudioRange(start: 12, end: 16, offset: 10, duration: 5)
        XCTAssertEqual(range?.start, 2)
        XCTAssertEqual(range?.end, 5)
        XCTAssertEqual(range?.duration, 3)
    }

    func testUnavailableOrInvalidRangesAreRejected() {
        XCTAssertNil(SegmentAudioRange(start: 1, end: 2, offset: 5, duration: 10))
        XCTAssertNil(SegmentAudioRange(start: 4, end: 3, offset: 0, duration: 10))
        XCTAssertNil(SegmentAudioRange(start: .nan, end: 3, offset: 0, duration: 10))
    }
}

final class TranscriptReviewReportTests: XCTestCase {
    private func library() throws -> MeetingLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return try MeetingLibrary(root: root)
    }

    private func write(_ report: TranscriptReviewReport, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(report).write(to: url, options: .atomic)
    }

    func testMarksMatchOnlyOriginalRawTextAndSegmentInSelectedMeeting() throws {
        let library = try library()
        var meeting = Meeting(title: "Планы", source: "Пример")
        let segment = TranscriptSegment(start: 1, end: 2, speaker: "Я", text: "сверим смету")
        meeting.segments = [segment]
        let meetingURL = library.meetingsDirectory.appendingPathComponent(meeting.id.uuidString + ".json")
        try JSONEncoder().encode(meeting).write(to: meetingURL, options: .atomic)
        let before = try Data(contentsOf: meetingURL)
        let mark = TranscriptReviewReport.Mark(segmentID: segment.id, originalText: segment.text, reason: "Спорное слово",
                                               reading: "репетиция", evidence: "Сверено с записью")
        try write(.init(schemaVersion: 1, meetingID: meeting.id, marks: [mark]), at: library.transcriptReviewURL(meeting.id))
        let stored = try XCTUnwrap(library.transcriptReviewMarks(for: meeting.id)[segment.id])
        XCTAssertTrue(stored.matches(segment))
        XCTAssertEqual(stored.reading, "репетиция")
        var edited = segment
        edited.text = segment.displayText
        XCTAssertFalse(stored.matches(edited))
        var rerecognized = segment
        rerecognized.id = UUID()
        XCTAssertFalse(stored.matches(rerecognized))
        XCTAssertEqual(try Data(contentsOf: meetingURL), before)
        XCTAssertEqual(try library.all(), [meeting])
        XCTAssertFalse(MarkdownExporter.render(meeting).contains("репетиция"))
        XCTAssertTrue(MeetingSearch.fragments(in: try library.all(), query: "репетиция").isEmpty)
        meeting.deletedAt = Date()
        try JSONEncoder().encode(meeting).write(to: meetingURL, options: .atomic)
        XCTAssertFalse(library.transcriptReviewMarks(for: meeting.id).isEmpty)
        try library.purgeTrashed(meeting.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.transcriptReviewURL(meeting.id).path))
    }

    func testForeignInvalidAndConflictingReportsDoNotSupplyMarks() throws {
        let library = try library(), id = UUID(), url = library.transcriptReviewURL(id)
        let mark = TranscriptReviewReport.Mark(segmentID: UUID(), originalText: "Один", reason: "Проверить число")
        let other = TranscriptReviewReport.Mark(segmentID: UUID(), originalText: "Два", reason: "Сверить имя")
        let blank = TranscriptReviewReport.Mark(segmentID: UUID(), originalText: "Три", reason: "  ")
        XCTAssertTrue(library.transcriptReviewMarks(for: id).isEmpty)
        for (version, meetingID) in [(2, id), (1, UUID())] {
            try write(.init(schemaVersion: version, meetingID: meetingID, marks: [mark]), at: url)
            XCTAssertTrue(library.transcriptReviewMarks(for: id).isEmpty)
        }
        try write(.init(schemaVersion: 1, meetingID: id, marks: [mark, mark, other, blank]), at: url)
        XCTAssertEqual(Set(library.transcriptReviewMarks(for: id).keys), [other.segmentID])
        try Data("{}".utf8).write(to: url)
        XCTAssertTrue(library.transcriptReviewMarks(for: id).isEmpty)
    }

    func testDecodingLegacyReportWithoutDismissedField() throws {
        let meetingID = UUID(), segmentID = UUID()
        let json = """
        {
          "schemaVersion": 1,
          "meetingID": "\(meetingID.uuidString)",
          "marks": [
            {
              "segmentID": "\(segmentID.uuidString)",
              "originalText": "Проверить дату",
              "reason": "Нечётко слышно число",
              "reading": "пятнадцатое",
              "evidence": "Уточнить по записи"
            }
          ]
        }
        """
        let report = try JSONDecoder().decode(TranscriptReviewReport.self, from: Data(json.utf8))
        XCTAssertEqual(report.marks.count, 1)
        XCTAssertNil(report.marks[0].dismissed)
    }

    func testDismissAndRestoreTranscriptReviewMarkPersistence() throws {
        let library = try library(), id = UUID(), url = library.transcriptReviewURL(id)
        let first = TranscriptReviewReport.Mark(segmentID: UUID(), originalText: "Первая реплика", reason: "Проверить термин", reading: "Термин")
        let second = TranscriptReviewReport.Mark(segmentID: UUID(), originalText: "Вторая реплика", reason: "Сверить фамилию")
        try write(.init(schemaVersion: 1, meetingID: id, marks: [first, second]), at: url)

        XCTAssertFalse(try library.dismissTranscriptReviewMark(segmentID: first.segmentID, originalText: "Другой текст", for: id))
        XCTAssertFalse(try library.dismissTranscriptReviewMark(segmentID: UUID(), originalText: first.originalText, for: id))
        XCTAssertFalse(try library.restoreTranscriptReviewMark(segmentID: first.segmentID, originalText: first.originalText, for: id))

        XCTAssertTrue(try library.dismissTranscriptReviewMark(segmentID: first.segmentID, originalText: first.originalText, for: id))
        XCTAssertFalse(try library.dismissTranscriptReviewMark(segmentID: first.segmentID, originalText: first.originalText, for: id))

        let afterDismiss = library.transcriptReviewMarks(for: id)
        XCTAssertEqual(Set(afterDismiss.keys), [second.segmentID])

        let persistedDismissed = try JSONDecoder().decode(TranscriptReviewReport.self, from: Data(contentsOf: url))
        XCTAssertEqual(persistedDismissed.marks.first(where: { $0.segmentID == first.segmentID })?.dismissed, true)
        XCTAssertNil(persistedDismissed.marks.first(where: { $0.segmentID == second.segmentID })?.dismissed)

        XCTAssertFalse(try library.restoreTranscriptReviewMark(segmentID: first.segmentID, originalText: "Другой текст", for: id))
        XCTAssertTrue(try library.restoreTranscriptReviewMark(segmentID: first.segmentID, originalText: first.originalText, for: id))
        XCTAssertFalse(try library.restoreTranscriptReviewMark(segmentID: first.segmentID, originalText: first.originalText, for: id))

        let afterRestore = library.transcriptReviewMarks(for: id)
        XCTAssertEqual(Set(afterRestore.keys), [first.segmentID, second.segmentID])

        let persistedRestored = try JSONDecoder().decode(TranscriptReviewReport.self, from: Data(contentsOf: url))
        XCTAssertNil(persistedRestored.marks.first(where: { $0.segmentID == first.segmentID })?.dismissed)
    }
}
