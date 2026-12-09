import XCTest
@testable import PisaCore

final class MCPContextTests: XCTestCase {
    private var library: MeetingLibrary!
    private var handler: MCPHandler!

    override func setUpWithError() throws {
        library = try MeetingLibrary(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try enableMCP()
        handler = MCPHandler(library: library)
        _ = handler.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize"])
    }

    private func enableMCP() throws {
        var prefs = Preferences()
        prefs.mcpEnabled = true
        try library.savePreferences(prefs)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: library.root)
    }

    private func response(_ tool: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
        handler.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                        "params": ["name": tool, "arguments": arguments]])!
    }

    func testUnreadablePreferencesProduceProtocolErrorAndActionableMessage() throws {
        try library.savePreferences(Preferences())
        let path = library.root.appendingPathComponent("preferences.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path) }
        let list = try XCTUnwrap(handler.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        XCTAssertNil(list["result"])
        let error = try XCTUnwrap(list["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32603)
        let message = try XCTUnwrap(error["message"] as? String)
        XCTAssertTrue(message.contains("Доступ к библиотеке Pisa запрещён"))
        XCTAssertTrue(message.contains("доступ к Pisa"))
        XCTAssertTrue(message.contains("Конфиденциальность"))
        XCTAssertFalse(message.contains("Писи"))
        XCTAssertFalse(message.contains("Писе"))
        XCTAssertFalse(message.contains(path.path))
        let result = try XCTUnwrap(response("list_folders")["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let contentText = try XCTUnwrap(content.first?["text"] as? String)
        XCTAssertTrue(contentText.contains("Доступ к библиотеке Pisa запрещён"))
        XCTAssertFalse(contentText.contains("Писи"))
        XCTAssertFalse(contentText.contains("Писе"))
    }

    func testCorruptPreferencesProduceGenericProtocolErrorWithoutPath() throws {
        let path = library.root.appendingPathComponent("preferences.json")
        try Data("invalid json".utf8).write(to: path)
        let list = try XCTUnwrap(handler.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        XCTAssertNil(list["result"])
        let error = try XCTUnwrap(list["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32603)
        let message = try XCTUnwrap(error["message"] as? String)
        XCTAssertFalse(message.contains("Конфиденциальность"))
        XCTAssertFalse(message.contains(path.path))
    }

    private func payload(_ tool: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
        let reply = response(tool, arguments)
        let result = try XCTUnwrap(reply["result"] as? [String: Any], String(describing: reply))
        XCTAssertEqual(result["isError"] as? Bool, false)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        if let structured = result["structuredContent"] as? [String: Any] {
            XCTAssertEqual(NSDictionary(dictionary: structured), NSDictionary(dictionary: decoded))
        }
        return decoded
    }

    @discardableResult private func fixture(folder: UUID? = nil) throws -> Meeting {
        var meeting = Meeting(title: "Планы проекта", source: "Тест")
        meeting.date = ISO8601DateFormatter().date(from: "2026-11-05T10:00:00Z")!
        meeting.folderID = folder
        meeting.duration = 30
        meeting.status = .ready
        meeting.segments = [
            TranscriptSegment(start: 0, end: 5, speaker: "Борис", text: "Обсудим запуск."),
            TranscriptSegment(start: 8, end: 14, speaker: "Анна", text: "Пилот: бюджет 50 тысяч."),
            TranscriptSegment(start: 20, end: 25, speaker: "Борис", text: "Согласуем до пятницы.")
        ]
        try library.save(meeting)
        return meeting
    }

    func testSearchReturnsExactQuotesContextAndUsableFolderFilters() throws {
        let folder = MeetingFolder(name: "Бронирование")
        try library.saveFolders([folder])
        let meeting = try fixture(folder: folder.id)
        _ = try fixture()
        var deleted = try fixture(folder: folder.id)
        deleted.deletedAt = Date()
        try library.save(deleted)

        let result = try payload("search_transcripts", [
            "query": "бюджет пилот", "speaker": "анна", "folder_id": folder.id.uuidString,
            "date_from": "2026-11-05T09:00:00Z", "date_to": "2026-11-05T11:00:00Z"
        ])
        XCTAssertEqual(result["total"] as? Int, 1)
        XCTAssertEqual(result["complete"] as? Bool, true)
        let hits = try XCTUnwrap(result["matches"] as? [[String: Any]])
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hit["meeting_id"] as? String, meeting.id.uuidString)
        let segment = try XCTUnwrap(hit["segment"] as? [String: Any])
        XCTAssertEqual(segment["id"] as? String, meeting.segments[1].id.uuidString)
        XCTAssertEqual(segment["text"] as? String, "Пилот: бюджет 50 тысяч.")
        XCTAssertEqual(segment["index"] as? Int, 1)
        XCTAssertEqual((hit["context_before"] as? [[String: Any]])?.first?["text"] as? String, "Обсудим запуск.")
        XCTAssertEqual((hit["context_after"] as? [[String: Any]])?.first?["text"] as? String, "Согласуем до пятницы.")
        let summaries = try XCTUnwrap(result["meetings"] as? [[String: Any]])
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries.first?["folder_id"] as? String, folder.id.uuidString)
    }

    func testReadReturnsStableLinksAndDoesNotExposePrivateStorage() throws {
        var meeting = try fixture()
        meeting.segments[1].embedding = [0.5, 0.8]
        meeting.segments[1].audioFile = "private-track.caf"
        try library.save(meeting)
        let result = try payload("read_transcript", ["meeting_id": meeting.id.uuidString])
        let segments = try XCTUnwrap(result["segments"] as? [[String: Any]])
        let components = try XCTUnwrap(URLComponents(string: try XCTUnwrap(segments[1]["source_url"] as? String)))
        XCTAssertEqual(components.scheme, "pisa")
        XCTAssertEqual(components.host, "meeting")
        XCTAssertEqual(components.path.lowercased(), "/\(meeting.id.uuidString.lowercased())")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "segment" })?.value?.lowercased(),
                       meeting.segments[1].id.uuidString.lowercased())
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
        XCTAssertFalse(encoded.contains("private-track.caf"))
        XCTAssertFalse(encoded.contains(library.root.path))
        XCTAssertFalse(encoded.contains("embedding"))
    }

    func testPaginationNeverClaimsWholeTranscriptForASinglePage() throws {
        let meeting = try fixture()
        let first = try payload("read_transcript", ["meeting_id": meeting.id.uuidString, "limit": 1])
        XCTAssertEqual(first["total_segments"] as? Int, 3)
        XCTAssertEqual(first["returned"] as? Int, 1)
        XCTAssertEqual(first["has_more"] as? Bool, true)
        XCTAssertEqual(first["next_offset"] as? Int, 1)
        XCTAssertEqual(first["complete"] as? Bool, false)
        XCTAssertEqual(first["consistency"] as? String, "per_request")
        let last = try payload("read_transcript", ["meeting_id": meeting.id.uuidString, "offset": 2, "limit": 1])
        XCTAssertEqual(last["has_more"] as? Bool, false)
        XCTAssertTrue(last["next_offset"] is NSNull)
        XCTAssertEqual(last["complete"] as? Bool, false)
        let whole = try payload("read_transcript", ["meeting_id": meeting.id.uuidString])
        XCTAssertEqual(whole["complete"] as? Bool, true)
    }

    func testSearchPaginationAndExactPhraseMode() throws {
        let firstMeeting = try fixture()
        _ = try fixture()
        let first = try payload("search_transcripts", ["query": "пилот бюджет", "limit": 1, "context": 0])
        XCTAssertEqual(first["total"] as? Int, 2)
        XCTAssertEqual(first["has_more"] as? Bool, true)
        let second = try payload("search_transcripts", ["query": "пилот бюджет", "offset": 1, "limit": 1, "context": 0])
        let firstHits = try XCTUnwrap(first["matches"] as? [[String: Any]])
        let secondHits = try XCTUnwrap(second["matches"] as? [[String: Any]])
        XCTAssertNotEqual(firstHits.first?["meeting_id"] as? String, secondHits.first?["meeting_id"] as? String)
        XCTAssertEqual((firstHits.first?["context_before"] as? [[String: Any]])?.count, 0)
        let exact = try payload("search_transcripts", ["query": "бюджет пилот", "mode": "exact_phrase",
                                                     "meeting_id": firstMeeting.id.uuidString])
        XCTAssertEqual(exact["total"] as? Int, 0)
    }

    func testListFoldersAndExistingToolsKeepWorking() throws {
        let folder = MeetingFolder(name: "Проект")
        try library.saveFolders([folder])
        let meeting = try fixture(folder: folder.id)
        _ = try fixture()
        let folders = try payload("list_folders")
        let entries = try XCTUnwrap(folders["folders"] as? [[String: Any]])
        XCTAssertEqual(entries.first?["id"] as? String, folder.id.uuidString)
        XCTAssertEqual(entries.first?["meeting_count"] as? Int, 1)
        let list = try payload("list_meetings", ["folder_id": folder.id.uuidString])
        XCTAssertEqual(list["total"] as? Int, 1)
        let matches = try payload("search_meetings", ["query": "планы", "speaker": "АННА"])
        XCTAssertEqual(matches["total"] as? Int, 2)
        let read = try payload("read_transcript", ["meeting_id": meeting.id.uuidString])
        XCTAssertEqual((read["segments"] as? [[String: Any]])?.count, 3)
    }

    func testLegacySearchKeepsWhitespaceInTheSubstring() throws {
        let matching = Meeting(title: "Выпуск API завтра", source: "Тест")
        try library.save(matching)
        try library.save(Meeting(title: "Выпуск Capitol завтра", source: "Тест"))

        let result = try payload("search_meetings", ["query": " api "])
        let meetings = try XCTUnwrap(result["meetings"] as? [[String: Any]])
        XCTAssertEqual(meetings.compactMap { $0["id"] as? String }, [matching.id.uuidString])
    }

    func testDateFiltersApplyTimezoneAndPreserveSubmillisecondBounds() throws {
        var matching = try fixture()
        let base = matching.date
        matching.date = base.addingTimeInterval(0.123457)
        try library.save(matching)
        var earlier = try fixture()
        earlier.date = base.addingTimeInterval(0.123455)
        try library.save(earlier)
        var later = try fixture()
        later.date = base.addingTimeInterval(0.123459)
        try library.save(later)

        let result = try payload("list_meetings", [
            "date_from": "2026-11-05T15:30:00.123456000+05:30",
            "date_to": "2026-11-05T03:00:00.123458000-07:00",
        ])
        let meetings = try XCTUnwrap(result["meetings"] as? [[String: Any]])
        XCTAssertEqual(meetings.compactMap { $0["id"] as? String }, [matching.id.uuidString])
    }

    func testImpossibleDatesAndOffsetsReturnInvalidArguments() {
        for timestamp in [
            "2026-02-29T00:00:00Z",
            "2024-04-31T00:00:00Z",
            "2026-11-05T24:00:00Z",
            "2026-11-05T00:00:00+05:60",
            "2026-11-05T00:00:00-24:00",
            "2026-11-05T00:00:00.1234567890Z",
        ] {
            let error = response("list_meetings", ["date_from": timestamp])["error"] as? [String: Any]
            XCTAssertEqual(error?["code"] as? Int, -32602, timestamp)
        }
    }

    func testDraftAndUnknownSpeakerQualitySurvivesMCPSerialization() throws {
        var meeting = try fixture()
        meeting.status = .processing
        meeting.liveCommittedUntil = 12
        meeting.segments[1].speaker = "Спикер 1"
        try library.save(meeting)
        let result = try payload("read_transcript", ["meeting_id": meeting.id.uuidString])
        let summary = try XCTUnwrap(result["meeting"] as? [String: Any])
        let quality = try XCTUnwrap(summary["quality"] as? [String: Any])
        XCTAssertEqual(quality["transcript_complete"] as? Bool, false)
        XCTAssertEqual(quality["recording_coverage"] as? String, "unknown")
        XCTAssertEqual(quality["recognition_confidence"] as? String, "not_measured")
        let segments = try XCTUnwrap(result["segments"] as? [[String: Any]])
        let segmentQuality = try XCTUnwrap(segments[1]["quality"] as? [String: Any])
        XCTAssertEqual(segmentQuality["speaker_identification"] as? String, "unidentified")
        XCTAssertEqual(result["complete"] as? Bool, true, "A complete response can contain an unfinished transcript")
    }

    func testListMeetingsDistinguishesSavedStopsFromFailures() throws {
        let cases: [(message: String?, status: String)] = [
            ("Обработка остановлена. Аудио сохранено.", "stopped"),
            ("Обработка остановлена. Аудио сохранено", "stopped"),
            ("Обработка прервалась. Аудио сохранено — можно повторить", "interrupted"),
            ("Обработка остановлена. Не удалось открыть private-track.caf", "failed"),
            (nil, "failed"),
        ]
        for (message, status) in cases {
            var meeting = Meeting(title: "Запись", source: "Тест")
            meeting.status = .failed
            meeting.error = message
            try library.save(meeting)

            let result = try payload("list_meetings", ["meeting_id": meeting.id.uuidString])
            let meetings = try XCTUnwrap(result["meetings"] as? [[String: Any]])
            let summary = try XCTUnwrap(meetings.first)
            XCTAssertEqual(summary["status"] as? String, status, message ?? "no saved error")
            try assertProcessingQuality(summary, status: status, state: status)

            let encoded = String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
            XCTAssertFalse(encoded.contains("private-track.caf"))
        }
    }

    func testReadTranscriptReportsAStoppedLiveDraftAsPartial() throws {
        var meeting = try fixture()
        meeting.status = .failed
        meeting.error = "Обработка остановлена. Аудио сохранено."
        meeting.liveCommittedUntil = 25
        try library.save(meeting)

        let result = try payload("read_transcript", ["meeting_id": meeting.id.uuidString])
        let summary = try XCTUnwrap(result["meeting"] as? [String: Any])
        XCTAssertEqual(summary["status"] as? String, "stopped")
        try assertProcessingQuality(summary, status: "stopped", state: "partial")
        XCTAssertEqual((summary["quality"] as? [String: Any])?["live_committed_until_seconds"] as? Double, 25)

        let segments = try XCTUnwrap(result["segments"] as? [[String: Any]])
        XCTAssertEqual(segments.count, 3)
        try assertProcessingQuality(XCTUnwrap(segments.first), status: "stopped", state: "partial")
    }

    private func assertProcessingQuality(_ object: [String: Any], status: String, state: String,
                                         file: StaticString = #filePath, line: UInt = #line) throws {
        let quality = try XCTUnwrap(object["quality"] as? [String: Any], file: file, line: line)
        XCTAssertEqual(quality["processing_status"] as? String, status, file: file, line: line)
        XCTAssertEqual(quality["transcript_state"] as? String, state, file: file, line: line)
        XCTAssertEqual(quality["transcript_complete"] as? Bool, false, file: file, line: line)
        let warnings = try XCTUnwrap(quality["warnings"] as? [String], file: file, line: line)
        XCTAssertEqual(warnings.filter { $0.hasPrefix("processing_") }, ["processing_\(status)"], file: file, line: line)
    }

    func testInvalidArgumentsAreRejectedRatherThanSilentlyBroadeningAccess() throws {
        let cases: [(String, [String: Any])] = [
            ("list_meetings", ["limit": 0]),
            ("list_meetings", ["limit": true]),
            ("list_meetings", ["offset": -1]),
            ("list_meetings", ["limit": 1.5]),
            ("list_meetings", ["folder_id": "../../elsewhere"]),
            ("list_meetings", ["speaker": "   "]),
            ("list_meetings", ["date_from": "2026-11-05"]),
            ("list_meetings", ["date_from": "2026-11-06T00:00:00Z", "date_to": "2026-11-05T00:00:00Z"]),
            ("search_meetings", ["query": "   "]),
            ("search_transcripts", ["query": "   "]),
            ("search_transcripts", ["query": "пилот", "mode": "semantic"]),
            ("search_transcripts", ["query": "пилот", "context": 4]),
            ("search_transcripts", ["query": "пилот", "unknown": true]),
            ("read_transcript", ["meeting_id": UUID().uuidString, "offset": "1"])
        ]
        for (name, args) in cases {
            let error = response(name, args)["error"] as? [String: Any]
            XCTAssertEqual(error?["code"] as? Int, -32602, "\(name): \(args)")
        }
    }

    func testNewToolsRespectRevocationAndTrash() throws {
        var meeting = try fixture()
        meeting.deletedAt = Date()
        try library.save(meeting)
        XCTAssertEqual(try payload("search_transcripts", ["query": "бюджет"])["total"] as? Int, 0)
        XCTAssertNotNil(response("read_transcript", ["meeting_id": meeting.id.uuidString])["error"])
        var prefs = try library.preferences()
        prefs.mcpEnabled = false
        try library.savePreferences(prefs)
        for name in ["search_transcripts", "list_folders"] {
            let error = try XCTUnwrap(response(name, ["query": "бюджет"])["error"] as? [String: Any])
            XCTAssertEqual(error["code"] as? Int, -32001)
            let message = try XCTUnwrap(error["message"] as? String)
            XCTAssertEqual(message, "MCP отключён в настройках Pisa")
            XCTAssertFalse(message.contains("Писи"))
        }
    }

    func testReadTranscriptMissingMeetingReturnsNotFoundError() throws {
        let reply = response("read_transcript", ["meeting_id": UUID().uuidString])
        XCTAssertNil(reply["result"])
        let error = try XCTUnwrap(reply["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? Int, -32602)
        XCTAssertEqual(error["message"] as? String, "Meeting not found")
    }

    func testClientConfigurationPreservesSpacesUnicodeQuotesAndControlCharacters() throws {
        for path in ["/Applications/Pisa.app/Contents/Helpers/pisa-mcp",
                     "/Папка с пробелами/\"Pisa\"\\test\n\t\u{7F}.app/Contents/Helpers/pisa-mcp"] {
            let configuration = MCPClientConfiguration.toml(commandPath: path)
            let prefix = "[mcp_servers.pisa]\ncommand = "
            XCTAssertTrue(configuration.hasPrefix(prefix))
            let literal = String(configuration.dropFirst(prefix.count))
            XCTAssertEqual(try JSONDecoder().decode(String.self, from: Data(literal.utf8)), path)
            XCTAssertEqual(configuration.components(separatedBy: "\n").count, 2)
        }
    }

    func testSkipEmbeddingsUserInfoKeyDropsEmbeddingOnlyWhenEnabled() throws {
        var meeting = try fixture()
        meeting.segments[0].embedding = [0.125, -0.25, 0.5, 0.75]
        meeting.segments[0].embeddingDuration = 2.4
        meeting.segments[0].speakerEvidenceIsMixed = true
        meeting.segments[0].independentRecognitionLanguage = true
        meeting.segments[0].audioFile = "track-mic.caf"
        let encoded = try JSONEncoder().encode(meeting)

        let defaultDecoded = try JSONDecoder().decode(Meeting.self, from: encoded)
        XCTAssertEqual(defaultDecoded.segments[0].embedding, [0.125, -0.25, 0.5, 0.75])

        let explicitFalseDecoder = JSONDecoder()
        explicitFalseDecoder.userInfo[TranscriptSegment.skipEmbeddingsUserInfoKey] = false
        let falseDecoded = try explicitFalseDecoder.decode(Meeting.self, from: encoded)
        XCTAssertEqual(falseDecoded.segments[0].embedding, [0.125, -0.25, 0.5, 0.75])

        let skipDecoder = JSONDecoder()
        skipDecoder.userInfo[TranscriptSegment.skipEmbeddingsUserInfoKey] = true
        let skipped = try skipDecoder.decode(Meeting.self, from: encoded)
        XCTAssertNil(skipped.segments[0].embedding)
        XCTAssertEqual(skipped.segments[0].id, meeting.segments[0].id)
        XCTAssertEqual(skipped.segments[0].start, meeting.segments[0].start)
        XCTAssertEqual(skipped.segments[0].end, meeting.segments[0].end)
        XCTAssertEqual(skipped.segments[0].speaker, meeting.segments[0].speaker)
        XCTAssertEqual(skipped.segments[0].text, meeting.segments[0].text)
        XCTAssertEqual(skipped.segments[0].embeddingDuration, 2.4)
        XCTAssertEqual(skipped.segments[0].speakerEvidenceIsMixed, true)
        XCTAssertEqual(skipped.segments[0].independentRecognitionLanguage, true)
        XCTAssertEqual(skipped.segments[0].audioFile, "track-mic.caf")
    }

    func testCacheReusesUnchangedMeetingsAndInvalidatesOnAtomicAndInPlaceEdits() throws {
        let folder = MeetingFolder(name: "Кэш")
        try library.saveFolders([folder])

        var first = Meeting(title: "Первая встреча", source: "Тест")
        first.date = ISO8601DateFormatter().date(from: "2026-11-05T10:00:00Z")!
        first.folderID = folder.id
        first.status = .ready
        first.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Текст один АААА")]
        try library.save(first)

        var second = Meeting(title: "Вторая встреча", source: "Тест")
        second.date = ISO8601DateFormatter().date(from: "2026-11-05T09:00:00Z")!
        second.status = .ready
        second.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Борис", text: "Текст два ББББ")]
        try library.save(second)

        let initialList = try payload("list_meetings")
        XCTAssertEqual(initialList["total"] as? Int, 2)
        XCTAssertEqual(handler.cacheStats, .init(hits: 0, misses: 2))

        let repeatedList = try payload("list_meetings")
        XCTAssertEqual(NSDictionary(dictionary: repeatedList), NSDictionary(dictionary: initialList))
        XCTAssertEqual(handler.cacheStats, .init(hits: 2, misses: 2))

        let firstRead = try payload("read_transcript", ["meeting_id": first.id.uuidString])
        XCTAssertEqual((firstRead["segments"] as? [[String: Any]])?.first?["text"] as? String, "Текст один АААА")
        XCTAssertEqual(handler.cacheStats, .init(hits: 3, misses: 2))

        let folders = try payload("list_folders")
        XCTAssertEqual((folders["folders"] as? [[String: Any]])?.first?["meeting_count"] as? Int, 1)
        XCTAssertEqual(handler.cacheStats, .init(hits: 5, misses: 2))

        // Atomic save with the exact same byte length and no sleep must invalidate immediately.
        first.segments[0].text = "Текст один ВВВВ"
        try library.save(first)

        let updatedFirstRead = try payload("read_transcript", ["meeting_id": first.id.uuidString])
        XCTAssertEqual((updatedFirstRead["segments"] as? [[String: Any]])?.first?["text"] as? String, "Текст один ВВВВ")
        XCTAssertEqual(handler.cacheStats, .init(hits: 5, misses: 3))

        let afterAtomicList = try payload("list_meetings")
        XCTAssertEqual(afterAtomicList["total"] as? Int, 2)
        XCTAssertEqual(handler.cacheStats, .init(hits: 7, misses: 3))

        // In-place overwrite keeping the same inode must also invalidate immediately.
        let secondURL = library.meetingsDirectory.appendingPathComponent("\(second.id.uuidString).json")
        let inodeBefore = (try FileManager.default.attributesOfItem(atPath: secondURL.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        second.segments[0].text = "Текст два ГГГГ"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let updatedData = try encoder.encode(second)
        let handle = try FileHandle(forWritingTo: secondURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: updatedData)
        try handle.close()
        let inodeAfter = (try FileManager.default.attributesOfItem(atPath: secondURL.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        XCTAssertEqual(inodeBefore, inodeAfter)

        let searchAfterInPlace = try payload("search_transcripts", ["query": "ГГГГ"])
        XCTAssertEqual(searchAfterInPlace["total"] as? Int, 1)
        XCTAssertEqual(handler.cacheStats, .init(hits: 8, misses: 4))

        let readSecond = try payload("read_transcript", ["meeting_id": second.id.uuidString])
        XCTAssertEqual((readSecond["segments"] as? [[String: Any]])?.first?["text"] as? String, "Текст два ГГГГ")
        XCTAssertEqual(handler.cacheStats, .init(hits: 9, misses: 4))
    }

    func testCacheInvalidatesOnTrashAndFileDeletion() throws {
        let folder = MeetingFolder(name: "Корзина")
        try library.saveFolders([folder])

        var first = try fixture(folder: folder.id)
        let second = try fixture(folder: folder.id)

        XCTAssertEqual(try payload("list_meetings")["total"] as? Int, 2)
        XCTAssertEqual(((try payload("list_folders")["folders"] as? [[String: Any]])?.first?["meeting_count"]) as? Int, 2)

        first.deletedAt = Date()
        try library.save(first)

        let afterTrashList = try payload("list_meetings")
        XCTAssertEqual(afterTrashList["total"] as? Int, 1)
        XCTAssertEqual((afterTrashList["meetings"] as? [[String: Any]])?.first?["id"] as? String, second.id.uuidString)
        XCTAssertEqual(((try payload("list_folders")["folders"] as? [[String: Any]])?.first?["meeting_count"]) as? Int, 1)

        let trashedReply = response("read_transcript", ["meeting_id": first.id.uuidString])
        XCTAssertEqual((trashedReply["error"] as? [String: Any])?["message"] as? String, "Meeting is in Trash")

        let secondURL = library.meetingsDirectory.appendingPathComponent("\(second.id.uuidString).json")
        try FileManager.default.removeItem(at: secondURL)

        XCTAssertEqual(try payload("list_meetings")["total"] as? Int, 0)
        XCTAssertEqual(((try payload("list_folders")["folders"] as? [[String: Any]])?.first?["meeting_count"]) as? Int, 0)

        let missingReply = response("read_transcript", ["meeting_id": second.id.uuidString])
        XCTAssertEqual((missingReply["error"] as? [String: Any])?["message"] as? String, "Meeting not found")
    }

    func testWarmCacheHandlesLargeLibraryAndConcurrentRequests() throws {
        let folder = MeetingFolder(name: "Нагрузка")
        try library.saveFolders([folder])

        let embedding = [Float](repeating: 0.25, count: 192)
        var savedIDs: [UUID] = []
        for index in 0..<30 {
            var meeting = Meeting(title: "Встреча \(index)", source: "Тест")
            meeting.date = Date(timeIntervalSince1970: 1_760_000_000 + Double(index * 60))
            meeting.folderID = folder.id
            meeting.duration = 1800
            meeting.status = .ready
            meeting.segments = (0..<60).map { segmentIndex in
                var segment = TranscriptSegment(
                    start: Double(segmentIndex * 10),
                    end: Double(segmentIndex * 10 + 8),
                    speaker: segmentIndex.isMultiple(of: 2) ? "Анна" : "Борис",
                    text: "Реплика \(segmentIndex) про квартальный отчёт \(1000 + index)"
                )
                segment.embedding = embedding
                return segment
            }
            try library.save(meeting)
            savedIDs.append(meeting.id)
        }

        XCTAssertEqual(try payload("list_meetings", ["limit": 100])["total"] as? Int, 30)
        XCTAssertEqual(handler.cacheStats, .init(hits: 0, misses: 30))

        XCTAssertEqual(try payload("list_meetings", ["limit": 100])["total"] as? Int, 30)
        XCTAssertEqual(((try payload("list_folders")["folders"] as? [[String: Any]])?.first?["meeting_count"]) as? Int, 30)
        XCTAssertEqual(try payload("search_transcripts", ["query": "отчёт 1017"])["total"] as? Int, 60)
        XCTAssertEqual(handler.cacheStats.misses, 30)
        XCTAssertEqual(handler.cacheStats.hits, 90)

        let errorsLock = NSLock()
        var failures: [String] = []
        DispatchQueue.concurrentPerform(iterations: 16) { iteration in
            let request: [String: Any]
            switch iteration % 4 {
            case 0:
                request = ["jsonrpc": "2.0", "id": 100 + iteration, "method": "tools/call",
                           "params": ["name": "list_meetings", "arguments": ["limit": 30]]]
            case 1:
                request = ["jsonrpc": "2.0", "id": 100 + iteration, "method": "tools/call",
                           "params": ["name": "list_folders", "arguments": [:]]]
            case 2:
                request = ["jsonrpc": "2.0", "id": 100 + iteration, "method": "tools/call",
                           "params": ["name": "search_transcripts", "arguments": ["query": "отчёт 5", "limit": 50]]]
            default:
                let meetingID = savedIDs[iteration % savedIDs.count].uuidString
                request = ["jsonrpc": "2.0", "id": 100 + iteration, "method": "tools/call",
                           "params": ["name": "read_transcript", "arguments": ["meeting_id": meetingID, "limit": 60]]]
            }
            guard let reply = handler.handle(request),
                  let result = reply["result"] as? [String: Any],
                  result["isError"] as? Bool == false else {
                errorsLock.lock()
                failures.append("Request \(iteration) failed")
                errorsLock.unlock()
                return
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "; "))
        XCTAssertEqual(handler.cacheStats.misses, 30)
    }

    func testPreferencesDefaultDisablesMCPAndRequiresOptInMigrationFromVersion1() throws {
        let fresh = Preferences()
        XCTAssertFalse(fresh.mcpEnabled)
        XCTAssertEqual(fresh.mcpAccessVersion, Preferences.currentMCPAccessVersion)
        XCTAssertEqual(Preferences.currentMCPAccessVersion, 2)

        let freshLibrary = try MeetingLibrary(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: freshLibrary.root) }
        let loadedDefault = try freshLibrary.preferences()
        XCTAssertFalse(loadedDefault.mcpEnabled)
        XCTAssertEqual(loadedDefault.mcpAccessVersion, 2)

        let freshHandler = MCPHandler(library: freshLibrary)
        _ = freshHandler.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize"])
        let disabledList = try XCTUnwrap(freshHandler.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"]))
        XCTAssertEqual((disabledList["error"] as? [String: Any])?["code"] as? Int, -32001)

        // Legacy v1 preferences with mcpEnabled = true must reset mcpEnabled to false for one-time opt-in.
        let legacyEnabledNoVersion = try JSONDecoder().decode(Preferences.self, from: Data(#"{"mcpEnabled":true}"#.utf8))
        XCTAssertFalse(legacyEnabledNoVersion.mcpEnabled)
        XCTAssertEqual(legacyEnabledNoVersion.mcpAccessVersion, 1)

        let legacyDisabledNoVersion = try JSONDecoder().decode(Preferences.self, from: Data(#"{"mcpEnabled":false}"#.utf8))
        XCTAssertFalse(legacyDisabledNoVersion.mcpEnabled)
        XCTAssertEqual(legacyDisabledNoVersion.mcpAccessVersion, 1)

        let legacyVersion1Enabled = try JSONDecoder().decode(Preferences.self, from: Data(#"{"mcpEnabled":true,"mcpAccessVersion":1}"#.utf8))
        XCTAssertFalse(legacyVersion1Enabled.mcpEnabled)
        XCTAssertEqual(legacyVersion1Enabled.mcpAccessVersion, 1)

        // Explicit v2 opt-in and opt-out persist across save/reload.
        var optedIn = Preferences()
        optedIn.mcpEnabled = true
        let encodedOptIn = try JSONEncoder().encode(optedIn)
        let decodedOptIn = try JSONDecoder().decode(Preferences.self, from: encodedOptIn)
        XCTAssertTrue(decodedOptIn.mcpEnabled)
        XCTAssertEqual(decodedOptIn.mcpAccessVersion, 2)

        let v2Disabled = try JSONDecoder().decode(Preferences.self, from: Data(#"{"mcpEnabled":false,"mcpAccessVersion":2}"#.utf8))
        XCTAssertFalse(v2Disabled.mcpEnabled)
        XCTAssertEqual(v2Disabled.mcpAccessVersion, 2)
    }
}
