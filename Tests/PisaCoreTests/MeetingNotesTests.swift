import XCTest
@testable import PisaCore

final class MeetingNotesTests: XCTestCase {
    func testHasContentAndNormalized() {
        XCTAssertFalse(MeetingNotes.hasContent(""))
        XCTAssertFalse(MeetingNotes.hasContent("   \n\t \r\n "))
        XCTAssertTrue(MeetingNotes.hasContent("  [04:12] Важно "))

        XCTAssertEqual(MeetingNotes.normalized("   \r\n\t "), "")
        XCTAssertEqual(
            MeetingNotes.normalized("Первый пункт\r\n\r\nВторой пункт   \r\n\r\n  "),
            "Первый пункт\n\nВторой пункт"
        )
        XCTAssertEqual(
            MeetingNotes.normalized("  С отступом\n\nИ ещё строка\t \n"),
            "  С отступом\n\nИ ещё строка"
        )
    }

    func testParseTimecodeValidAndInvalid() {
        XCTAssertEqual(MeetingNotes.parseTimecode("00:00"), 0)
        XCTAssertEqual(MeetingNotes.parseTimecode("04:12"), 252)
        XCTAssertEqual(MeetingNotes.parseTimecode("[18:42]"), 1122)
        XCTAssertEqual(MeetingNotes.parseTimecode("4:12"), 252)
        XCTAssertEqual(MeetingNotes.parseTimecode("120:05"), 7205)
        XCTAssertEqual(MeetingNotes.parseTimecode("1:05:09"), 3909)
        XCTAssertEqual(MeetingNotes.parseTimecode("[01:05:09]"), 3909)
        XCTAssertEqual(MeetingNotes.parseTimecode("99:59:59"), 359_999)

        XCTAssertNil(MeetingNotes.parseTimecode(""))
        XCTAssertNil(MeetingNotes.parseTimecode("[]"))
        XCTAssertNil(MeetingNotes.parseTimecode("[12:75]"))
        XCTAssertNil(MeetingNotes.parseTimecode("[12:99]"))
        XCTAssertNil(MeetingNotes.parseTimecode("1:60:00"))
        XCTAssertNil(MeetingNotes.parseTimecode("100:00:00"))
        XCTAssertNil(MeetingNotes.parseTimecode("1000:00"))
        XCTAssertNil(MeetingNotes.parseTimecode("4:5"))
        XCTAssertNil(MeetingNotes.parseTimecode("1:5:09"))
        XCTAssertNil(MeetingNotes.parseTimecode("[18:42"))
        XCTAssertNil(MeetingNotes.parseTimecode("18:42]"))
        XCTAssertNil(MeetingNotes.parseTimecode("[[18:42]]"))
        XCTAssertNil(MeetingNotes.parseTimecode(" 18:42 "))
        XCTAssertNil(MeetingNotes.parseTimecode("١٨:٤٢"))
    }

    func testTokenizeLine() {
        XCTAssertEqual(MeetingNotes.tokenize(""), [])
        XCTAssertEqual(
            MeetingNotes.tokenize("созвон в 14:00 и [abc] и [12:75]"),
            [.text("созвон в 14:00 и [abc] и [12:75]")]
        )
        XCTAssertEqual(
            MeetingNotes.tokenize("[04:12] Начали встречу, в 14:00 созвон, [12:75] пропуск, [1:05:09] финал."),
            [
                .timecode(display: "04:12", seconds: 252),
                .text(" Начали встречу, в 14:00 созвон, [12:75] пропуск, "),
                .timecode(display: "1:05:09", seconds: 3909),
                .text(" финал.")
            ]
        )
    }

    func testResolveTarget() {
        XCTAssertNil(MeetingNotes.resolveTarget(for: 10, in: []))

        let shortSegment = TranscriptSegment(start: 10, end: 18, speaker: "Анна", text: "Короткая реплика")
        let nextSegment = TranscriptSegment(start: 26, end: 32, speaker: "Борис", text: "Следующая реплика")
        let longMonologue = TranscriptSegment(start: 40, end: 85, speaker: "Анна", text: "Длинный монолог на 45 секунд")
        let segments = [shortSegment, nextSegment, longMonologue]

        // Inside short segment -> starts from segment.start
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: 15, in: segments),
            NoteTimestampTarget(segmentID: shortSegment.id, seekTime: 10)
        )

        // Pause 2s after short segment -> resolves to shortSegment from its start
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: 20, in: segments),
            NoteTimestampTarget(segmentID: shortSegment.id, seekTime: 10)
        )

        // Long monologue at +10s (<= 15s) -> starts from segment.start
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: 50, in: segments),
            NoteTimestampTarget(segmentID: longMonologue.id, seekTime: 40)
        )

        // Long monologue (45s) at +28s (68s) -> seconds - 4.0 (64s)
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: 68, in: segments),
            NoteTimestampTarget(segmentID: longMonologue.id, seekTime: 64)
        )

        // Negative or non-finite timestamp falls back to 0 -> first segment
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: -5, in: segments),
            NoteTimestampTarget(segmentID: shortSegment.id, seekTime: 10)
        )
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: .nan, in: segments),
            NoteTimestampTarget(segmentID: shortSegment.id, seekTime: 10)
        )
    }

    func testMarkdownExporterSkipsWhitespaceNotesAndNormalizesContent() {
        var emptyMeeting = Meeting(title: "Встреча без заметок", source: "Тест")
        emptyMeeting.notes = "  \n\t \r\n "
        emptyMeeting.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Привет")]
        let emptyMarkdown = MarkdownExporter.render(emptyMeeting)
        XCTAssertFalse(emptyMarkdown.contains("## Заметки"))

        var notedMeeting = Meeting(title: "Встреча с заметками", source: "Тест")
        notedMeeting.notes = "[00:02] Первый тезис\r\n\r\nВторой тезис  \r\n\n"
        notedMeeting.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Привет")]
        let notedMarkdown = MarkdownExporter.render(notedMeeting)
        XCTAssertTrue(notedMarkdown.contains("## Заметки\n\n[00:02] Первый тезис\n\nВторой тезис\n\n## Расшифровка"))
    }

    func testMCPHandlerExposesMeetingNotes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = try MeetingLibrary(root: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let handler = MCPHandler(library: library)
        _ = handler.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize"])

        var meeting = Meeting(title: "Планы релиза", source: "Тест")
        meeting.status = .ready
        meeting.notes = "[01:15] Проверить бюджет"
        meeting.segments = [TranscriptSegment(start: 70, end: 80, speaker: "Анна", text: "Утвердим сроки")]
        try library.save(meeting)

        func payload(_ tool: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
            let reply = try XCTUnwrap(handler.handle([
                "jsonrpc": "2.0",
                "id": 2,
                "method": "tools/call",
                "params": ["name": tool, "arguments": arguments]
            ]))
            let result = try XCTUnwrap(reply["result"] as? [String: Any])
            XCTAssertEqual(result["isError"] as? Bool, false)
            let content = try XCTUnwrap(result["content"] as? [[String: Any]])
            let text = try XCTUnwrap(content.first?["text"] as? String)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }

        let read = try payload("read_transcript", ["meeting_id": meeting.id.uuidString])
        let readMeeting = try XCTUnwrap(read["meeting"] as? [String: Any])
        XCTAssertEqual(readMeeting["notes"] as? String, "[01:15] Проверить бюджет")

        let list = try payload("list_meetings")
        let listMeetings = try XCTUnwrap(list["meetings"] as? [[String: Any]])
        XCTAssertEqual(listMeetings.first?["notes"] as? String, "[01:15] Проверить бюджет")

        let search = try payload("search_meetings", ["query": "бюджет"])
        let searchMeetings = try XCTUnwrap(search["meetings"] as? [[String: Any]])
        XCTAssertEqual(searchMeetings.first?["notes"] as? String, "[01:15] Проверить бюджет")
    }
}
