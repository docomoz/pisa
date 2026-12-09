import Foundation
import XCTest
@testable import PisaCore

final class LibrarySchemaResilienceTests: XCTestCase {
    private func temporaryLibrary() throws -> MeetingLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try MeetingLibrary(root: root)
    }

    func testLegacyJSONWithoutSchemaVersionDecodesAndSavesSchemaVersion1() throws {
        let library = try temporaryLibrary()
        let meetingID = UUID()
        let segmentID = UUID()
        let folderID = UUID()
        let voiceID = UUID()

        let legacyMeetingJSON = """
        {
            "id": "\(meetingID.uuidString)",
            "title": "Старая встреча",
            "date": 750000000,
            "source": "Толк",
            "duration": 42,
            "status": "ready",
            "segments": [
                {
                    "id": "\(segmentID.uuidString)",
                    "start": 0,
                    "end": 5,
                    "speaker": "Анна",
                    "text": "Привет"
                }
            ],
            "audioFiles": [],
            "audioOffsets": {},
            "notes": ""
        }
        """
        let meetingURL = library.meetingsDirectory.appendingPathComponent("\(meetingID.uuidString).json")
        try Data(legacyMeetingJSON.utf8).write(to: meetingURL)

        let legacyPreferencesJSON = """
        {
            "automaticRecording": true,
            "mcpEnabled": false,
            "vocabulary": "Pisa",
            "keepAudio": false,
            "quietProcessing": false
        }
        """
        try Data(legacyPreferencesJSON.utf8).write(to: library.root.appendingPathComponent("preferences.json"))

        let legacyFolderJSON = """
        [
            {
                "id": "\(folderID.uuidString)",
                "name": "Продукт"
            }
        ]
        """
        try Data(legacyFolderJSON.utf8).write(to: library.root.appendingPathComponent("folders.json"))

        let legacyVoiceJSON = """
        [
            {
                "id": "\(voiceID.uuidString)",
                "name": "Анна",
                "samples": [[1, 0]]
            }
        ]
        """
        try Data(legacyVoiceJSON.utf8).write(to: library.root.appendingPathComponent("voices.json"))

        let meeting = try library.read(meetingID)
        XCTAssertEqual(meeting.schemaVersion, 1)
        XCTAssertEqual(meeting.title, "Старая встреча")
        XCTAssertEqual(meeting.segments.count, 1)

        let preferences = try library.preferences()
        XCTAssertEqual(preferences.schemaVersion, 1)
        XCTAssertTrue(preferences.automaticRecording)
        XCTAssertFalse(preferences.mcpEnabled)
        XCTAssertEqual(preferences.vocabulary, "Pisa")
        XCTAssertFalse(preferences.keepAudio)
        XCTAssertFalse(preferences.usesQuietProcessing)

        let emptyPreferences = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyPreferences.schemaVersion, 1)
        XCTAssertFalse(emptyPreferences.automaticRecording)
        XCTAssertFalse(emptyPreferences.mcpEnabled)
        XCTAssertTrue(emptyPreferences.keepAudio)
        XCTAssertEqual(emptyPreferences.vocabulary, "")
        XCTAssertTrue(emptyPreferences.usesQuietProcessing)

        XCTAssertThrowsError(try JSONDecoder().decode(Preferences.self, from: Data("{corrupt".utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(Preferences.self, from: Data("[]".utf8)))

        let folders = try library.folders()
        XCTAssertEqual(folders.count, 1)
        XCTAssertEqual(folders[0].schemaVersion, 1)
        XCTAssertEqual(folders[0].iconName, "folder")

        let voices = try library.voices()
        XCTAssertEqual(voices.count, 1)
        XCTAssertEqual(voices[0].schemaVersion, 1)
        XCTAssertEqual(voices[0].model, "titanet-large-v1")

        try library.save(meeting)
        try library.savePreferences(preferences)
        try library.saveFolders(folders)
        try library.saveVoices(voices)

        let savedMeeting = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: meetingURL)) as? [String: Any])
        XCTAssertEqual(savedMeeting["schemaVersion"] as? Int, 1)

        let savedPrefs = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: library.root.appendingPathComponent("preferences.json"))) as? [String: Any])
        XCTAssertEqual(savedPrefs["schemaVersion"] as? Int, 1)

        let savedFolders = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: library.root.appendingPathComponent("folders.json"))) as? [[String: Any]])
        XCTAssertEqual(savedFolders.first?["schemaVersion"] as? Int, 1)

        let savedVoices = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: library.root.appendingPathComponent("voices.json"))) as? [[String: Any]])
        XCTAssertEqual(savedVoices.first?["schemaVersion"] as? Int, 1)
    }

    func testForwardCompatibilityWithFutureFieldsUnknownEnumsAndBrokenSegments() throws {
        let library = try temporaryLibrary()
        let meetingID = UUID()
        let segmentID = UUID()
        let futureMeetingJSON = """
        {
            "schemaVersion": 2,
            "id": "\(meetingID.uuidString)",
            "title": "Созвон · 10 ноября, 10:00",
            "date": 750000000,
            "source": "Zoom",
            "duration": 120,
            "status": "summarizing",
            "titleOrigin": "cloudAI",
            "audioArchive": "opusV2",
            "futureSummary": {"bullets": ["A", "B"]},
            "segments": [
                {
                    "id": "\(segmentID.uuidString)",
                    "start": 1,
                    "end": 4,
                    "speaker": "Иван",
                    "text": "Проверим совместимость",
                    "track": "remote",
                    "audioStart": 1.0,
                    "audioEnd": 4.0,
                    "confidence": 0.97
                },
                {
                    "start": 5,
                    "speaker": "Broken"
                }
            ]
        }
        """
        let meeting = try JSONDecoder().decode(Meeting.self, from: Data(futureMeetingJSON.utf8))
        XCTAssertEqual(meeting.schemaVersion, 2)
        XCTAssertEqual(meeting.status, .ready)
        XCTAssertEqual(meeting.titleOrigin, .custom)
        XCTAssertFalse(meeting.needsGeneratedTitle)
        XCTAssertNil(meeting.audioArchive)
        XCTAssertEqual(meeting.segments.count, 1)
        XCTAssertEqual(meeting.segments.first?.id, segmentID)
        XCTAssertEqual(meeting.segments.first?.text, "Проверим совместимость")

        try library.save(meeting)
        let resavedJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: Data(contentsOf: library.meetingsDirectory.appendingPathComponent("\(meetingID.uuidString).json"))
            ) as? [String: Any]
        )
        XCTAssertEqual(resavedJSON["schemaVersion"] as? Int, 2)

        let emptyFutureMeetingJSON = """
        {
            "schemaVersion": 2,
            "id": "\(UUID().uuidString)",
            "date": 750000000,
            "status": "summarizing",
            "segments": []
        }
        """
        let emptyFutureMeeting = try JSONDecoder().decode(Meeting.self, from: Data(emptyFutureMeetingJSON.utf8))
        XCTAssertEqual(emptyFutureMeeting.status, .failed)

        let voiceID = UUID()
        let exampleID = UUID()
        let futureVoicesJSON = """
        [
            {
                "schemaVersion": 2,
                "id": "\(voiceID.uuidString)",
                "name": "Ольга",
                "samples": [[1, 0]],
                "futureMetadata": "v2",
                "examples": [
                    {
                        "id": "\(exampleID.uuidString)",
                        "file": "clip.caf",
                        "meetingID": "\(meetingID.uuidString)",
                        "segmentID": "\(segmentID.uuidString)",
                        "embedding": [1, 0],
                        "excludedFromRecognition": true,
                        "exclusionReason": "noiseFloor",
                        "futureExampleTag": 42
                    },
                    {
                        "file": "corrupt-example.caf"
                    }
                ]
            },
            {
                "name": "Missing ID Profile"
            }
        ]
        """
        try Data(futureVoicesJSON.utf8).write(to: library.root.appendingPathComponent("voices.json"))
        let voices = try library.voices()
        XCTAssertEqual(voices.count, 1)
        XCTAssertEqual(voices[0].id, voiceID)
        XCTAssertEqual(voices[0].schemaVersion, 2)
        XCTAssertEqual(voices[0].examples?.count, 1)
        XCTAssertEqual(voices[0].examples?.first?.excludedFromRecognition, true)
        XCTAssertNil(voices[0].examples?.first?.exclusionReason)
        XCTAssertNil(VoiceMatcher.identify([1, 0], profiles: voices))

        try Data("{corrupt".utf8).write(to: library.root.appendingPathComponent("voices.json"))
        XCTAssertThrowsError(try library.voices())
    }

    func testCorruptMeetingFilesAreIsolatedPreservedAndDoNotBreakLibraryOrMCP() throws {
        let library = try temporaryLibrary()

        var first = Meeting(title: "Первая встреча", source: "Толк")
        first.date = Date(timeIntervalSince1970: 1_700_000_100)
        first.status = .ready
        first.audioFiles = ["shared.caf"]
        first.segments = [TranscriptSegment(start: 0, end: 4, speaker: "Борис", text: "Бюджет утверждён.")]
        try library.save(first)

        var second = Meeting(title: "Вторая встреча", source: "Zoom")
        second.date = Date(timeIntervalSince1970: 1_700_000_200)
        second.status = .ready
        second.deletedAt = Date()
        second.audioFiles = ["shared.caf", "trashed-only.caf"]
        second.segments = [TranscriptSegment(start: 0, end: 3, speaker: "Анна", text: "Синхронизация команды.")]
        try library.save(second)

        var third = Meeting(title: "Третья встреча", source: "Meet")
        third.date = Date(timeIntervalSince1970: 1_700_000_300)
        third.status = .ready
        third.segments = [TranscriptSegment(start: 0, end: 3, speaker: "Анна", text: "Бюджет второго квартала.")]
        try library.save(third)

        try Data([1, 2, 3]).write(to: library.audioURL("shared.caf"))
        try Data([4, 5, 6]).write(to: library.audioURL("trashed-only.caf"))

        let corruptFiles: [(name: String, data: Data)] = [
            ("broken.json", Data("{broken".utf8)),
            ("empty.json", Data()),
            ("missing-id.json", Data("{\"title\":\"Без идентификатора\",\"date\":750000000}".utf8))
        ]
        for (name, data) in corruptFiles {
            try data.write(to: library.meetingsDirectory.appendingPathComponent(name))
        }

        let report = try library.loadAll()
        XCTAssertEqual(report.meetings.map(\.id), [third.id, first.id])
        XCTAssertEqual(Set(report.skippedFiles), Set(["broken.json", "empty.json", "missing-id.json"]))
        XCTAssertEqual(try library.all().map(\.id), [third.id, first.id])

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
        XCTAssertEqual(listPayload["total"] as? Int, 2)
        let listedMeetings = try XCTUnwrap(listPayload["meetings"] as? [[String: Any]])
        XCTAssertEqual(listedMeetings.compactMap { $0["id"] as? String }, [third.id.uuidString, first.id.uuidString])

        let searchReply = try XCTUnwrap(handler.handle([
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "search_transcripts", "arguments": ["query": "бюджет"]]
        ]))
        let searchResult = try XCTUnwrap(searchReply["result"] as? [String: Any])
        XCTAssertEqual(searchResult["isError"] as? Bool, false)
        let searchPayload = try XCTUnwrap(searchResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(searchPayload["total"] as? Int, 2)

        // Purging a trashed meeting must keep audio files when an unreadable meeting file cannot be ruled out.
        try library.purgeTrashed(second.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try library.audioURL("shared.caf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try library.audioURL("trashed-only.caf").path))

        // Corrupt files must remain untouched on disk.
        for (name, expectedData) in corruptFiles {
            let url = library.meetingsDirectory.appendingPathComponent(name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            XCTAssertEqual(try Data(contentsOf: url), expectedData)
        }
    }

    func testPermissionDeniedMeetingFileThrowsInsteadOfReturningPartialLibrary() throws {
        try XCTSkipIf(geteuid() == 0, "Root bypasses POSIX file permissions")

        let library = try temporaryLibrary()
        let first = Meeting(title: "Доступная", source: "Толк")
        let locked = Meeting(title: "Защищённая", source: "Толк")
        try library.save(first)
        try library.save(locked)

        let lockedURL = library.meetingsDirectory.appendingPathComponent("\(locked.id.uuidString).json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: lockedURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockedURL.path) }

        XCTAssertThrowsError(try library.loadAll())
        XCTAssertThrowsError(try library.all())

        var mcpPrefs = Preferences()
        mcpPrefs.mcpEnabled = true
        try library.savePreferences(mcpPrefs)

        let handler = MCPHandler(library: library)
        _ = handler.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize"])
        let reply = try XCTUnwrap(handler.handle([
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "list_meetings", "arguments": [:]]
        ]))
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let message = try XCTUnwrap(content.first?["text"] as? String)
        XCTAssertTrue(message.contains("Доступ к библиотеке Pisa запрещён"))
    }

    func testCorruptFolderElementsAreIsolatedAndCorruptPreferencesOrFoldersDoNotBreakLibrary() throws {
        let library = try temporaryLibrary()

        var meeting = Meeting(title: "Встреча при сбое настроек", source: "Толк")
        meeting.date = Date(timeIntervalSince1970: 1_700_000_500)
        meeting.status = .ready
        meeting.segments = [TranscriptSegment(start: 0, end: 4, speaker: "Анна", text: "Изоляция сбоев папок")]
        try library.save(meeting)

        let firstFolderID = UUID()
        let secondFolderID = UUID()
        let partialFoldersJSON = """
        [
            {
                "id": "\(firstFolderID.uuidString)",
                "name": "Продукт"
            },
            {
                "id": "not-a-uuid",
                "name": "Битая папка"
            },
            {
                "name": "Папка без ID"
            },
            {
                "id": "\(secondFolderID.uuidString)",
                "name": "Команда"
            }
        ]
        """
        try Data(partialFoldersJSON.utf8).write(to: library.root.appendingPathComponent("folders.json"))

        let folders = try library.folders()
        XCTAssertEqual(folders.map(\.id), [firstFolderID, secondFolderID])
        XCTAssertEqual(folders.map(\.name), ["Продукт", "Команда"])

        var prefs = Preferences()
        prefs.mcpEnabled = true
        try library.savePreferences(prefs)
        try Data("{corrupt".utf8).write(to: library.root.appendingPathComponent("folders.json"))

        XCTAssertThrowsError(try library.folders())
        XCTAssertEqual(try library.all().map(\.id), [meeting.id])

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

        try Data("{corrupt".utf8).write(to: library.root.appendingPathComponent("preferences.json"))
        XCTAssertThrowsError(try library.preferences())
        XCTAssertEqual(try library.all().map(\.id), [meeting.id])

        let failClosedReply = try XCTUnwrap(handler.handle([
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "list_meetings", "arguments": [:]]
        ]))
        let failClosedResult = try XCTUnwrap(failClosedReply["result"] as? [String: Any])
        XCTAssertEqual(failClosedResult["isError"] as? Bool, true)
    }

    func testPermissionDeniedFoldersFileThrowsInsteadOfReturningEmpty() throws {
        try XCTSkipIf(geteuid() == 0, "Root bypasses POSIX file permissions")

        let library = try temporaryLibrary()
        try library.saveFolders([MeetingFolder(name: "Закрытая папка")])
        let foldersURL = library.root.appendingPathComponent("folders.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: foldersURL.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: foldersURL.path) }

        XCTAssertThrowsError(try library.folders()) { error in
            XCTAssertTrue(MeetingLibrary.isPermissionDenied(error))
        }
    }
}
