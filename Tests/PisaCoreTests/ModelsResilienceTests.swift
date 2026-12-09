import Foundation
import XCTest
@testable import PisaCore

final class ModelsResilienceTests: XCTestCase {
    private func temporaryLibrary() throws -> MeetingLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try MeetingLibrary(root: root)
    }

    func testMalformedOrMissingSegmentIDUsesDeterministicUUIDAndSurvivesRenameSaveReload() throws {
        let library = try temporaryLibrary()
        let meetingID = UUID()
        let firstSegmentID = UUID()

        func makeJSON(secondSegmentIDEntry: String, secondText: String = "readable second turn") -> Data {
            let json = """
            {
                "schemaVersion": 1,
                "id": "\(meetingID.uuidString)",
                "title": "Исходная встреча",
                "date": 750000000,
                "source": "Толк",
                "duration": 10,
                "status": "ready",
                "segments": [
                    {
                        "id": "\(firstSegmentID.uuidString)",
                        "start": 0,
                        "end": 2,
                        "speaker": "Анна",
                        "text": "first turn"
                    },
                    {
                        \(secondSegmentIDEntry)
                        "start": 2,
                        "end": 5,
                        "speaker": "Борис",
                        "text": "\(secondText)"
                    }
                ]
            }
            """
            return Data(json.utf8)
        }

        let invalidIDData = makeJSON(secondSegmentIDEntry: #""id": "invalid-id","#)
        var meeting = try JSONDecoder().decode(Meeting.self, from: invalidIDData)
        let repeatedDecode = try JSONDecoder().decode(Meeting.self, from: invalidIDData)
        let missingIDDecode = try JSONDecoder().decode(Meeting.self, from: makeJSON(secondSegmentIDEntry: ""))
        let nullIDDecode = try JSONDecoder().decode(Meeting.self, from: makeJSON(secondSegmentIDEntry: #""id": null,"#))
        let differentTextDecode = try JSONDecoder().decode(
            Meeting.self,
            from: makeJSON(secondSegmentIDEntry: #""id": "invalid-id","#, secondText: "different second turn")
        )

        XCTAssertEqual(meeting.segments.count, 2)
        XCTAssertEqual(meeting.segments[0].id, firstSegmentID)
        XCTAssertEqual(meeting.segments[1].text, "readable second turn")

        let repairedID = meeting.segments[1].id
        XCTAssertEqual(repairedID, repeatedDecode.segments[1].id)
        XCTAssertEqual(repairedID, missingIDDecode.segments[1].id)
        XCTAssertEqual(repairedID, nullIDDecode.segments[1].id)
        XCTAssertNotEqual(repairedID, differentTextDecode.segments[1].id)

        XCTAssertTrue(meeting.rename(to: "Переименованная встреча"))
        try library.save(meeting)

        let reloaded = try library.read(meetingID)
        XCTAssertEqual(reloaded.title, "Переименованная встреча")
        XCTAssertEqual(reloaded.segments.count, 2)
        XCTAssertEqual(reloaded.segments[1].id, repairedID)
        XCTAssertEqual(reloaded.segments[1].text, "readable second turn")
    }

    func testUnparseableSegmentElementIsPreservedAcrossRenameSaveAndReload() throws {
        let library = try temporaryLibrary()
        let meetingID = UUID()
        let firstSegmentID = UUID()
        let thirdSegmentID = UUID()

        let json = """
        {
            "schemaVersion": 1,
            "id": "\(meetingID.uuidString)",
            "title": "Встреча с повреждённой репликой",
            "date": 750000000,
            "source": "Zoom",
            "duration": 15,
            "status": "ready",
            "segments": [
                {
                    "id": "\(firstSegmentID.uuidString)",
                    "start": 0,
                    "end": 3,
                    "speaker": "Анна",
                    "text": "first valid"
                },
                {
                    "start": "bad",
                    "text": 123,
                    "custom": "keep-me",
                    "nested": {
                        "flag": true,
                        "items": [1, 2.5, null]
                    }
                },
                {
                    "id": "\(thirdSegmentID.uuidString)",
                    "start": 6,
                    "end": 9,
                    "speaker": "Борис",
                    "text": "third valid"
                }
            ]
        }
        """

        var meeting = try JSONDecoder().decode(Meeting.self, from: Data(json.utf8))
        XCTAssertEqual(meeting.segments.count, 2)
        XCTAssertEqual(meeting.segments.map(\.text), ["first valid", "third valid"])

        XCTAssertTrue(meeting.rename(to: "После переименования"))
        try library.save(meeting)

        let savedURL = library.meetingsDirectory.appendingPathComponent("\(meetingID.uuidString).json")
        let savedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: savedURL)) as? [String: Any])
        XCTAssertEqual(savedObject["title"] as? String, "После переименования")

        let savedSegments = try XCTUnwrap(savedObject["segments"] as? [Any])
        XCTAssertEqual(savedSegments.count, 3)

        let firstSaved = try XCTUnwrap(savedSegments[0] as? [String: Any])
        XCTAssertEqual(firstSaved["text"] as? String, "first valid")

        let preservedSaved = try XCTUnwrap(savedSegments[1] as? [String: Any])
        XCTAssertEqual(preservedSaved["custom"] as? String, "keep-me")
        XCTAssertEqual(preservedSaved["start"] as? String, "bad")
        XCTAssertEqual(preservedSaved["text"] as? Int, 123)
        let nested = try XCTUnwrap(preservedSaved["nested"] as? [String: Any])
        XCTAssertEqual(nested["flag"] as? Bool, true)
        let items = try XCTUnwrap(nested["items"] as? [Any])
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items[0] as? Int, 1)
        XCTAssertEqual((items[1] as? NSNumber)?.doubleValue, 2.5)
        XCTAssertTrue(items[2] is NSNull)

        let thirdSaved = try XCTUnwrap(savedSegments[2] as? [String: Any])
        XCTAssertEqual(thirdSaved["text"] as? String, "third valid")

        var reloaded = try library.read(meetingID)
        XCTAssertEqual(reloaded, meeting)
        XCTAssertEqual(reloaded.segments.map(\.text), ["first valid", "third valid"])

        // Even if live segments are cleared later, unparsed elements are not dropped on save.
        reloaded.segments.removeAll()
        try library.save(reloaded)
        let resavedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: savedURL)) as? [String: Any])
        let resavedSegments = try XCTUnwrap(resavedObject["segments"] as? [[String: Any]])
        XCTAssertEqual(resavedSegments.count, 1)
        XCTAssertEqual(resavedSegments.first?["custom"] as? String, "keep-me")
    }

    func testNonArraySegmentsFailsClosedWhileNullOrMissingDefaultsToEmpty() throws {
        let library = try temporaryLibrary()
        let badID = UUID()

        func meetingJSON(segmentsFragment: String) -> Data {
            let text = """
            {
                "schemaVersion": 1,
                "id": "\(badID.uuidString)",
                "title": "Проверка сегментов",
                "date": 750000000,
                "source": "Толк",
                "status": "ready"\(segmentsFragment)
            }
            """
            return Data(text.utf8)
        }

        let corruptStringData = meetingJSON(segmentsFragment: #", "segments": "corrupt""#)
        try corruptStringData.write(to: library.meetingsDirectory.appendingPathComponent("\(badID.uuidString).json"))

        XCTAssertThrowsError(try JSONDecoder().decode(Meeting.self, from: corruptStringData))
        XCTAssertThrowsError(try JSONDecoder().decode(Meeting.self, from: meetingJSON(segmentsFragment: #", "segments": {}"#)))
        XCTAssertThrowsError(try JSONDecoder().decode(Meeting.self, from: meetingJSON(segmentsFragment: #", "segments": 42"#)))
        XCTAssertThrowsError(try library.read(badID))

        let report = try library.loadAll()
        XCTAssertTrue(report.meetings.isEmpty)
        XCTAssertEqual(report.skippedFiles, ["\(badID.uuidString).json"])

        let nullSegments = try JSONDecoder().decode(Meeting.self, from: meetingJSON(segmentsFragment: #", "segments": null"#))
        XCTAssertTrue(nullSegments.segments.isEmpty)

        let omittedSegments = try JSONDecoder().decode(Meeting.self, from: meetingJSON(segmentsFragment: ""))
        XCTAssertTrue(omittedSegments.segments.isEmpty)
    }

    func testMalformedNonNullDeletedAtFailsClosedAcrossLibraryAndMCP() throws {
        let library = try temporaryLibrary()

        var active = Meeting(title: "Активная встреча", source: "Толк")
        active.date = Date(timeIntervalSince1970: 1_700_000_100)
        active.status = .ready
        active.segments = [TranscriptSegment(start: 0, end: 3, speaker: "Анна", text: "Открытая заметка")]
        try library.save(active)

        var trashed = Meeting(title: "Удалённая встреча", source: "Zoom")
        trashed.date = Date(timeIntervalSince1970: 1_700_000_200)
        trashed.status = .ready
        trashed.deletedAt = Date()
        trashed.audioFiles = ["protected.caf"]
        trashed.segments = [TranscriptSegment(start: 0, end: 2, speaker: "Борис", text: "Корзина")]
        try library.save(trashed)

        try Data([1, 2, 3]).write(to: library.audioURL("protected.caf"))

        let badStringID = UUID()
        let badStringJSON = """
        {
            "schemaVersion": 1,
            "id": "\(badStringID.uuidString)",
            "title": "Скрытая удалённая",
            "date": 750000000,
            "source": "Meet",
            "status": "ready",
            "deletedAt": "not-a-date",
            "audioFiles": ["protected.caf"],
            "segments": [
                {
                    "id": "\(UUID().uuidString)",
                    "start": 0,
                    "end": 4,
                    "speaker": "Анна",
                    "text": "Секретная удалённая фраза"
                }
            ]
        }
        """
        let badBoolID = UUID()
        let badBoolJSON = """
        {
            "schemaVersion": 1,
            "id": "\(badBoolID.uuidString)",
            "title": "Невалидный флаг",
            "date": 750000000,
            "source": "Meet",
            "status": "ready",
            "deletedAt": true,
            "segments": []
        }
        """

        try Data(badStringJSON.utf8).write(to: library.meetingsDirectory.appendingPathComponent("\(badStringID.uuidString).json"))
        try Data(badBoolJSON.utf8).write(to: library.meetingsDirectory.appendingPathComponent("\(badBoolID.uuidString).json"))

        XCTAssertThrowsError(try JSONDecoder().decode(Meeting.self, from: Data(badStringJSON.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(Meeting.self, from: Data(badBoolJSON.utf8)))
        XCTAssertThrowsError(try library.read(badStringID))
        XCTAssertThrowsError(try library.read(badBoolID))

        let report = try library.loadAll()
        XCTAssertEqual(report.meetings.map(\.id), [active.id])
        XCTAssertEqual(
            Set(report.skippedFiles),
            Set(["\(badStringID.uuidString).json", "\(badBoolID.uuidString).json"])
        )
        XCTAssertEqual(try library.all().map(\.id), [active.id])
        XCTAssertEqual(Set(try library.all(includeDeleted: true).map(\.id)), Set([active.id, trashed.id]))

        var mcpPrefs = Preferences()
        mcpPrefs.mcpEnabled = true
        try library.savePreferences(mcpPrefs)

        let handler = MCPHandler(library: library)
        _ = handler.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize"])

        let listReply = try XCTUnwrap(handler.handle([
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "list_meetings", "arguments": [:]]
        ]))
        let listResult = try XCTUnwrap(listReply["result"] as? [String: Any])
        XCTAssertEqual(listResult["isError"] as? Bool, false)
        let listPayload = try XCTUnwrap(listResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(listPayload["total"] as? Int, 1)
        let listedMeetings = try XCTUnwrap(listPayload["meetings"] as? [[String: Any]])
        XCTAssertEqual(listedMeetings.compactMap { $0["id"] as? String }, [active.id.uuidString])

        let searchReply = try XCTUnwrap(handler.handle([
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "search_transcripts", "arguments": ["query": "Секретная"]]
        ]))
        let searchResult = try XCTUnwrap(searchReply["result"] as? [String: Any])
        XCTAssertEqual(searchResult["isError"] as? Bool, false)
        let searchPayload = try XCTUnwrap(searchResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(searchPayload["total"] as? Int, 0)

        let readReply = try XCTUnwrap(handler.handle([
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "read_transcript", "arguments": ["meeting_id": badStringID.uuidString]]
        ]))
        let readResult = try XCTUnwrap(readReply["result"] as? [String: Any])
        XCTAssertEqual(readResult["isError"] as? Bool, true)

        // AudioFileReferenceSnapshot must still protect audio referenced by the skipped file.
        try library.purgeTrashed(trashed.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try library.audioURL("protected.caf").path))

        // Explicit null or omitted deletedAt must still decode as nil.
        let nullDeletedAtJSON = """
        {
            "schemaVersion": 1,
            "id": "\(UUID().uuidString)",
            "title": "Null deletedAt",
            "date": 750000000,
            "source": "Толк",
            "deletedAt": null
        }
        """
        let omittedDeletedAtJSON = """
        {
            "schemaVersion": 1,
            "id": "\(UUID().uuidString)",
            "title": "Omitted deletedAt",
            "date": 750000000,
            "source": "Толк"
        }
        """
        XCTAssertNil(try JSONDecoder().decode(Meeting.self, from: Data(nullDeletedAtJSON.utf8)).deletedAt)
        XCTAssertNil(try JSONDecoder().decode(Meeting.self, from: Data(omittedDeletedAtJSON.utf8)).deletedAt)
    }

    func testFinishTranscriptionClearsPreservedUnparsedSegments() throws {
        let library = try temporaryLibrary()
        let meetingID = UUID()

        let json = """
        {
            "schemaVersion": 1,
            "id": "\(meetingID.uuidString)",
            "title": "Повторная расшифровка",
            "date": 750000000,
            "source": "Толк",
            "duration": 12,
            "status": "failed",
            "segments": [
                {
                    "id": "\(UUID().uuidString)",
                    "start": 0,
                    "end": 3,
                    "speaker": "Анна",
                    "text": "старая реплика"
                },
                {
                    "start": "bad",
                    "text": 123,
                    "custom": "stale-corrupt-entry"
                }
            ]
        }
        """

        var meeting = try JSONDecoder().decode(Meeting.self, from: Data(json.utf8))
        XCTAssertEqual(meeting.segments.map(\.text), ["старая реплика"])

        let freshSegment = TranscriptSegment(start: 0, end: 4, speaker: "Борис", text: "свежая реплика")
        meeting.segments = [freshSegment]
        meeting.finishTranscription()
        try library.save(meeting)

        let savedURL = library.meetingsDirectory.appendingPathComponent("\(meetingID.uuidString).json")
        let savedObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: savedURL)) as? [String: Any])
        let savedSegments = try XCTUnwrap(savedObject["segments"] as? [[String: Any]])
        XCTAssertEqual(savedSegments.count, 1)
        XCTAssertEqual(savedSegments.first?["text"] as? String, "свежая реплика")
        XCTAssertNil(savedSegments.first?["custom"])

        let reloaded = try library.read(meetingID)
        XCTAssertEqual(reloaded.status, .ready)
        XCTAssertEqual(reloaded.segments, [freshSegment])
    }

    func testMalformedNonNullAudioFilesFailsClosedWhileNullOrMissingDefaultsToEmpty() throws {
        let library = try temporaryLibrary()
        let badID = UUID()

        func meetingJSON(audioFilesFragment: String) -> Data {
            let text = """
            {
                "schemaVersion": 1,
                "id": "\(badID.uuidString)",
                "title": "Проверка аудиофайлов",
                "date": 750000000,
                "source": "Толк",
                "status": "ready"\(audioFilesFragment)
            }
            """
            return Data(text.utf8)
        }

        let corruptStringData = meetingJSON(audioFilesFragment: #", "audioFiles": "corrupt""#)
        try corruptStringData.write(to: library.meetingsDirectory.appendingPathComponent("\(badID.uuidString).json"))

        XCTAssertThrowsError(try JSONDecoder().decode(Meeting.self, from: corruptStringData))
        XCTAssertThrowsError(try JSONDecoder().decode(Meeting.self, from: meetingJSON(audioFilesFragment: #", "audioFiles": {}"#)))
        XCTAssertThrowsError(try JSONDecoder().decode(Meeting.self, from: meetingJSON(audioFilesFragment: #", "audioFiles": [123]"#)))
        XCTAssertThrowsError(try library.read(badID))

        let report = try library.loadAll()
        XCTAssertTrue(report.meetings.isEmpty)
        XCTAssertEqual(report.skippedFiles, ["\(badID.uuidString).json"])

        let nullAudioFiles = try JSONDecoder().decode(Meeting.self, from: meetingJSON(audioFilesFragment: #", "audioFiles": null"#))
        XCTAssertTrue(nullAudioFiles.audioFiles.isEmpty)

        let omittedAudioFiles = try JSONDecoder().decode(Meeting.self, from: meetingJSON(audioFilesFragment: ""))
        XCTAssertTrue(omittedAudioFiles.audioFiles.isEmpty)
    }

    func testTimecodeHandlesNonFiniteNegativeAndLargeValuesWithoutCrashing() {
        XCTAssertEqual(timecode(.nan), "00:00")
        XCTAssertEqual(timecode(.infinity), "00:00")
        XCTAssertEqual(timecode(-.infinity), "00:00")
        XCTAssertEqual(timecode(-5), "00:00")
        XCTAssertEqual(timecode(3661), "1:01:01")
        XCTAssertEqual(timecode(1e20), timecode(Double(Int.max / 2)))
    }
}
