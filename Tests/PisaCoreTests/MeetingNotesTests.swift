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

        // Long monologue followed by a long pause (> 6s) and another segment
        let seg1 = TranscriptSegment(start: 10, end: 40, speaker: "Анна", text: "Первая длинная реплика")
        let seg2 = TranscriptSegment(start: 90, end: 100, speaker: "Борис", text: "Вторая реплика")
        let pausedSegments = [seg1, seg2]

        // Short pause (4s <= 6s) after long seg1 (> 18s) -> resolves inside seg1 at end - 6s
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: 44, in: pausedSegments),
            NoteTimestampTarget(segmentID: seg1.id, seekTime: 34)
        )

        // Long pause (15s > 6s) after seg1 -> resolves to next segment seg2 from its start
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: 55, in: pausedSegments),
            NoteTimestampTarget(segmentID: seg2.id, seekTime: 90)
        )

        // Long pause after the very last segment -> resolves to last segment at seconds - 4s
        XCTAssertEqual(
            MeetingNotes.resolveTarget(for: 120, in: pausedSegments),
            NoteTimestampTarget(segmentID: seg2.id, seekTime: 116)
        )
    }

    func testTimecodeInsertionEditCases() {
        // Empty string
        let empty = MeetingNotes.timecodeInsertionEdit(
            in: "",
            selectedRange: NSRange(location: 0, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(empty.replacementRange, NSRange(location: 0, length: 0))
        XCTAssertEqual(empty.replacementString, "[23:10] ")
        XCTAssertEqual(empty.resultingText, "[23:10] ")
        XCTAssertEqual(empty.newCursorLocation, 8)

        // Whitespace-only line with trailing newline
        let whitespaceLine = MeetingNotes.timecodeInsertionEdit(
            in: "Первая\n   \t \nТретья",
            selectedRange: NSRange(location: 9, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(whitespaceLine.replacementRange, NSRange(location: 7, length: 5))
        XCTAssertEqual(whitespaceLine.resultingText, "Первая\n[23:10] \nТретья")
        XCTAssertEqual(whitespaceLine.newCursorLocation, 15)

        // End of non-empty line with trailing spaces (no trailing newline and with newline)
        let endOfLine = MeetingNotes.timecodeInsertionEdit(
            in: "Обсудили релиз   ",
            selectedRange: NSRange(location: 15, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(endOfLine.replacementRange, NSRange(location: 14, length: 3))
        XCTAssertEqual(endOfLine.replacementString, "\n[23:10] ")
        XCTAssertEqual(endOfLine.resultingText, "Обсудили релиз\n[23:10] ")
        XCTAssertEqual(endOfLine.newCursorLocation, 23)

        let endOfLineBeforeNext = MeetingNotes.timecodeInsertionEdit(
            in: "Первая мысль  \nВторая мысль",
            selectedRange: NSRange(location: 14, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(endOfLineBeforeNext.resultingText, "Первая мысль\n[23:10] \nВторая мысль")
        XCTAssertEqual(endOfLineBeforeNext.newCursorLocation, 21)

        // Middle of a word -> shifts left to word start
        let midWord = MeetingNotes.timecodeInsertionEdit(
            in: "проверить бюджет",
            selectedRange: NSRange(location: ("проверить бюд" as NSString).length, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(midWord.replacementRange, NSRange(location: 10, length: 0))
        XCTAssertEqual(midWord.resultingText, "проверить [23:10] бюджет")
        XCTAssertEqual(midWord.newCursorLocation, 18)

        let midWordAtLineStart = MeetingNotes.timecodeInsertionEdit(
            in: "бюджет",
            selectedRange: NSRange(location: 3, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(midWordAtLineStart.resultingText, "[23:10] бюджет")
        XCTAssertEqual(midWordAtLineStart.newCursorLocation, 8)

        // Between words with double spaces -> collapses spaces
        let betweenDoubleSpaces = MeetingNotes.timecodeInsertionEdit(
            in: "проверить  бюджет",
            selectedRange: NSRange(location: 10, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(betweenDoubleSpaces.resultingText, "проверить [23:10] бюджет")
        XCTAssertEqual(betweenDoubleSpaces.newCursorLocation, 18)

        let beforeWordAfterDoubleSpace = MeetingNotes.timecodeInsertionEdit(
            in: "проверить  бюджет",
            selectedRange: NSRange(location: 11, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(beforeWordAfterDoubleSpace.resultingText, "проверить [23:10] бюджет")
        XCTAssertEqual(beforeWordAfterDoubleSpace.newCursorLocation, 18)

        // Start of line before text
        let startOfLine = MeetingNotes.timecodeInsertionEdit(
            in: "проверить",
            selectedRange: NSRange(location: 0, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(startOfLine.resultingText, "[23:10] проверить")
        XCTAssertEqual(startOfLine.newCursorLocation, 8)

        // Selection is never deleted; selection inside a word shifts left to word start
        let selectedWord = MeetingNotes.timecodeInsertionEdit(
            in: "проверить бюджет завтра",
            selectedRange: NSRange(location: 10, length: 6),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(selectedWord.resultingText, "проверить [23:10] бюджет завтра")
        XCTAssertEqual(selectedWord.newCursorLocation, 18)

        let selectedInsideWord = MeetingNotes.timecodeInsertionEdit(
            in: "проверить бюджет завтра",
            selectedRange: NSRange(location: 11, length: 3),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(selectedInsideWord.resultingText, "проверить [23:10] бюджет завтра")
        XCTAssertEqual(selectedInsideWord.newCursorLocation, 18)

        let selectedAfterNonSpace = MeetingNotes.timecodeInsertionEdit(
            in: "проверить бюджет",
            selectedRange: NSRange(location: 9, length: 7),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(selectedAfterNonSpace.resultingText, "проверить [23:10]  бюджет")
        XCTAssertEqual(selectedAfterNonSpace.newCursorLocation, 18)

        // Out-of-bounds range is safely clamped
        let clamped = MeetingNotes.timecodeInsertionEdit(
            in: "привет",
            selectedRange: NSRange(location: 999, length: 10),
            formattedTimecode: "00:05"
        )
        XCTAssertEqual(clamped.resultingText, "привет\n[00:05] ")
        XCTAssertEqual(clamped.newCursorLocation, 15)

        // Emoji (UTF-16 surrogate pairs) preserve exact UTF-16 NSRange and newCursorLocation
        let emojiLine = "Обсудили запуск 🚀 и бюджет"
        let emojiMidWordCaret = ("Обсудили запуск 🚀 и бюд" as NSString).length
        XCTAssertEqual(emojiMidWordCaret, 24)
        let emojiMidWord = MeetingNotes.timecodeInsertionEdit(
            in: emojiLine,
            selectedRange: NSRange(location: emojiMidWordCaret, length: 0),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(emojiMidWord.replacementRange, NSRange(location: 21, length: 0))
        XCTAssertEqual(emojiMidWord.resultingText, "Обсудили запуск 🚀 и [23:10] бюджет")
        XCTAssertEqual(emojiMidWord.newCursorLocation, 29)
        XCTAssertEqual(emojiMidWord.newCursorLocation, ("Обсудили запуск 🚀 и [23:10] " as NSString).length)

        let emojiSelectionStart = ("Запуск 🚀 " as NSString).length
        XCTAssertEqual(emojiSelectionStart, 10)
        let emojiSelectedAfterSpace = MeetingNotes.timecodeInsertionEdit(
            in: "Запуск 🚀 релиз",
            selectedRange: NSRange(location: emojiSelectionStart, length: ("релиз" as NSString).length),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(emojiSelectedAfterSpace.replacementRange, NSRange(location: 10, length: 0))
        XCTAssertEqual(emojiSelectedAfterSpace.resultingText, "Запуск 🚀 [23:10] релиз")
        XCTAssertEqual(emojiSelectedAfterSpace.newCursorLocation, 18)
        XCTAssertEqual(emojiSelectedAfterSpace.newCursorLocation, ("Запуск 🚀 [23:10] " as NSString).length)

        let emojiAttachedSelection = MeetingNotes.timecodeInsertionEdit(
            in: "Запуск 🚀релиз",
            selectedRange: NSRange(location: ("Запуск 🚀" as NSString).length, length: ("релиз" as NSString).length),
            formattedTimecode: "23:10"
        )
        XCTAssertEqual(emojiAttachedSelection.replacementRange, NSRange(location: 7, length: 0))
        XCTAssertEqual(emojiAttachedSelection.resultingText, "Запуск [23:10] 🚀релиз")
        XCTAssertEqual(emojiAttachedSelection.newCursorLocation, 15)
        XCTAssertEqual(emojiAttachedSelection.newCursorLocation, ("Запуск [23:10] " as NSString).length)
    }

    func testNotesSearchHelpersAndLibrarySearchIndexNoteSnippets() async throws {
        let notes = "[01:15] Принести ёлку в офис\n\nПроверить Ёлку и ёлку ещё раз   \r\n"
        XCTAssertEqual(MeetingNotes.occurrenceCount(in: notes, query: "  елку "), 3)
        XCTAssertEqual(MeetingNotes.occurrenceCount(in: notes, query: "   "), 0)
        XCTAssertEqual(MeetingNotes.occurrenceCount(in: "май", query: "маи"), 0)
        XCTAssertEqual(MeetingNotes.occurrenceCount(in: "ааа", query: "аа"), 1)
        XCTAssertEqual(MeetingNotes.matchingLineIndices(in: notes, query: "ЕЛКУ"), [0, 2])
        XCTAssertEqual(MeetingNotes.matchingLineIndices(in: "   \n ", query: "елку"), [])

        let textSnippet = try XCTUnwrap(MeetingNotes.searchSnippet(in: notes, query: "елку"))
        XCTAssertEqual(textSnippet.text, "Заметка: Принести ёлку в офис")
        XCTAssertEqual(textSnippet.segmentCount, 2)
        XCTAssertEqual(textSnippet.occurrenceCount, 3)

        let timecodeSnippet = try XCTUnwrap(MeetingNotes.searchSnippet(in: notes, query: "01:15"))
        XCTAssertEqual(timecodeSnippet.text, "Заметка: [01:15] Принести ёлку в офис")
        XCTAssertEqual(timecodeSnippet.segmentCount, 1)
        XCTAssertEqual(timecodeSnippet.occurrenceCount, 1)

        let longNotes = "[05:00] " + String(repeating: "Длинное обсуждение деталей проекта. ", count: 5) + "Бюджет утвердили сегодня вечером."
        let longSnippet = try XCTUnwrap(MeetingNotes.searchSnippet(in: longNotes, query: "бюджет"))
        XCTAssertTrue(longSnippet.text.hasPrefix("Заметка: "))
        XCTAssertTrue(longSnippet.text.contains("Бюджет"))
        XCTAssertLessThanOrEqual(longSnippet.text.count, 96)

        var notesOnly = Meeting(title: "Созвон", source: "Микрофон")
        notesOnly.notes = "[01:15] Проверить бюджет"
        notesOnly.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Утвердим сроки")]

        let titleOnly = Meeting(title: "Бюджет на год", source: "Микрофон")

        var both = Meeting(title: "Планы", source: "Микрофон")
        both.notes = "Согласовать бюджет"
        both.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Борис", text: "Бюджет готов")]

        let index = LibrarySearchIndex()
        index.replace([notesOnly, titleOnly, both])

        let results: LibrarySearchIndex.Results = await withCheckedContinuation { continuation in
            index.searchWithSnippets("бюджет") { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(results.meetingIDs, [notesOnly.id, titleOnly.id, both.id])
        XCTAssertNil(results.snippets[titleOnly.id])
        XCTAssertNil(results.noteSnippets[titleOnly.id])
        XCTAssertNil(results.snippets[notesOnly.id])
        XCTAssertEqual(
            results.noteSnippets[notesOnly.id],
            TranscriptSearchNavigation.Snippet(text: "Заметка: Проверить бюджет", segmentCount: 1, occurrenceCount: 1)
        )
        XCTAssertEqual(results.snippets[both.id]?.text, "Бюджет готов")
        XCTAssertEqual(results.noteSnippets[both.id]?.text, "Заметка: Согласовать бюджет")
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
        let initReply = try XCTUnwrap(handler.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize"]))
        let initResult = try XCTUnwrap(initReply["result"] as? [String: Any])
        let instructions = try XCTUnwrap(initResult["instructions"] as? String)
        XCTAssertTrue(instructions.contains("notes"))
        XCTAssertTrue(instructions.contains("не приписывай утверждения из notes спикерам без подтверждения в segments"))

        var meeting = Meeting(title: "Планы релиза", source: "Zoom")
        meeting.status = .ready
        meeting.notes = "[01:15] Проверить бюджет и релиз"
        meeting.segments = [
            TranscriptSegment(start: 70, end: 80, speaker: "Анна", text: "Утвердим сроки"),
            TranscriptSegment(start: 85, end: 95, speaker: "Борис", text: "Обсудим релиз завтра")
        ]
        try library.save(meeting)

        var emptyNotesMeeting = Meeting(title: "Вторая встреча", source: "Zoom Бюджет")
        emptyNotesMeeting.status = .ready
        emptyNotesMeeting.notes = ""
        emptyNotesMeeting.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Привет")]
        try library.save(emptyNotesMeeting)

        var whitespaceNotesMeeting = Meeting(title: "Третья встреча", source: "Zoom")
        whitespaceNotesMeeting.status = .ready
        whitespaceNotesMeeting.notes = "   \n\t "
        whitespaceNotesMeeting.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Привет")]
        try library.save(whitespaceNotesMeeting)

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

        // read_transcript(offset: 0) includes both has_notes and notes (including empty notes string)
        let readPage0 = try payload("read_transcript", ["meeting_id": meeting.id.uuidString, "offset": 0, "limit": 1])
        let readMeeting0 = try XCTUnwrap(readPage0["meeting"] as? [String: Any])
        XCTAssertEqual(readMeeting0["notes"] as? String, "[01:15] Проверить бюджет и релиз")
        XCTAssertEqual(readMeeting0["has_notes"] as? Bool, true)

        let readEmpty = try payload("read_transcript", ["meeting_id": emptyNotesMeeting.id.uuidString])
        let readEmptyMeeting = try XCTUnwrap(readEmpty["meeting"] as? [String: Any])
        XCTAssertEqual(readEmptyMeeting["notes"] as? String, "")
        XCTAssertEqual(readEmptyMeeting["has_notes"] as? Bool, false)

        // read_transcript(offset: 1) omits notes, keeps has_notes
        let readPage1 = try payload("read_transcript", ["meeting_id": meeting.id.uuidString, "offset": 1, "limit": 1])
        let readMeeting1 = try XCTUnwrap(readPage1["meeting"] as? [String: Any])
        XCTAssertNil(readMeeting1["notes"])
        XCTAssertEqual(readMeeting1["has_notes"] as? Bool, true)

        // list_meetings omits notes, exposes has_notes
        let list = try payload("list_meetings")
        let listMeetings = try XCTUnwrap(list["meetings"] as? [[String: Any]])
        let listMain = try XCTUnwrap(listMeetings.first { ($0["id"] as? String) == meeting.id.uuidString })
        let listEmpty = try XCTUnwrap(listMeetings.first { ($0["id"] as? String) == emptyNotesMeeting.id.uuidString })
        let listWhitespace = try XCTUnwrap(listMeetings.first { ($0["id"] as? String) == whitespaceNotesMeeting.id.uuidString })
        XCTAssertNil(listMain["notes"])
        XCTAssertEqual(listMain["has_notes"] as? Bool, true)
        XCTAssertNil(listMain["matched_in"])
        XCTAssertNil(listEmpty["notes"])
        XCTAssertEqual(listEmpty["has_notes"] as? Bool, false)
        XCTAssertNil(listWhitespace["notes"])
        XCTAssertEqual(listWhitespace["has_notes"] as? Bool, false)

        // search_meetings omits notes, exposes has_notes and matched_in
        let searchBudget = try payload("search_meetings", ["query": "бюджет"])
        let budgetMeetings = try XCTUnwrap(searchBudget["meetings"] as? [[String: Any]])
        let budgetMain = try XCTUnwrap(budgetMeetings.first { ($0["id"] as? String) == meeting.id.uuidString })
        let budgetSource = try XCTUnwrap(budgetMeetings.first { ($0["id"] as? String) == emptyNotesMeeting.id.uuidString })
        XCTAssertNil(budgetMain["notes"])
        XCTAssertEqual(budgetMain["has_notes"] as? Bool, true)
        XCTAssertEqual(budgetMain["matched_in"] as? [String], ["notes"])
        XCTAssertNil(budgetSource["notes"])
        XCTAssertEqual(budgetSource["has_notes"] as? Bool, false)
        XCTAssertEqual(budgetSource["matched_in"] as? [String], ["source"])

        // Multi-field match preserves stable order: title, speakers, source, notes, transcript
        var multiMatch = Meeting(title: "Zoom-обсуждение", source: "Zoom")
        multiMatch.status = .ready
        multiMatch.notes = "Записано в Zoom"
        multiMatch.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Zoom Bot", text: "Запустили Zoom")]
        try library.save(multiMatch)

        let searchZoom = try payload("search_meetings", ["query": "zoom"])
        let zoomMeetings = try XCTUnwrap(searchZoom["meetings"] as? [[String: Any]])
        let multiEntry = try XCTUnwrap(zoomMeetings.first { ($0["id"] as? String) == multiMatch.id.uuidString })
        XCTAssertEqual(multiEntry["matched_in"] as? [String], ["title", "speakers", "source", "notes", "transcript"])
    }
}
