import Foundation
import XCTest
@testable import PisaCore

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ initialValue: Value) {
        self.storage = initialValue
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

final class MCPSnapshotTests: XCTestCase {
    private var root: URL!
    private var library: MeetingLibrary!
    private var snapshotRoot: URL!
    private var store: MCPSnapshotStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pisa-snapshot-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = try MeetingLibrary(root: root.appendingPathComponent("Library", isDirectory: true))
        snapshotRoot = root.appendingPathComponent("AppGroupMCP", isDirectory: true)
        store = MCPSnapshotStore(root: snapshotRoot)
        var prefs = Preferences()
        prefs.mcpEnabled = true
        try library.savePreferences(prefs)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func payload(using handler: MCPHandler, tool: String, arguments: [String: Any] = [:]) throws -> [String: Any] {
        let reply = try XCTUnwrap(handler.handle([
            "jsonrpc": "2.0",
            "id": 10,
            "method": "tools/call",
            "params": ["name": tool, "arguments": arguments]
        ]))
        let result = try XCTUnwrap(reply["result"] as? [String: Any], String(describing: reply))
        XCTAssertEqual(result["isError"] as? Bool, false, String(describing: reply))
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        if let structured = result["structuredContent"] as? [String: Any] {
            XCTAssertEqual(NSDictionary(dictionary: structured), NSDictionary(dictionary: decoded))
        }
        return decoded
    }

    func testSnapshotSanitizesAllowlistAndExcludesPrivateFieldsAndNotesFromResponses() throws {
        var prefs = try library.preferences()
        prefs.exportDisplayPath = "/Users/alice/SecretVault"
        prefs.exportBookmark = Data("secret-bookmark-bytes".utf8)
        prefs.vocabulary = "SecretGlossaryTerm"
        try library.savePreferences(prefs)

        var voice = VoiceProfile(name: "Алиса", samples: [[0.11, 0.22, 0.33]])
        voice.examples = [VoiceExample(file: "voice-sample.caf", meetingID: UUID(), segmentID: UUID(), embedding: [0.11, 0.22, 0.33])]
        try library.saveVoices([voice])

        let audioName = "secret-mic.caf"
        try Data([1, 2, 3]).write(to: library.audioURL(audioName))

        var meeting = Meeting(title: "Архитектурный разбор", source: "Zoom")
        meeting.date = ISO8601DateFormatter().date(from: "2026-11-06T12:00:00Z")!
        meeting.duration = 45
        meeting.status = .failed
        meeting.error = "Не удалось открыть /Users/alice/private-path.caf"
        meeting.notes = "Секретная заметка NDA-42"
        meeting.audioFiles = [audioName]
        meeting.audioOffsets = [audioName: 1.5]
        meeting.audioArchive = .pending
        var seg = TranscriptSegment(start: 2, end: 8, speaker: "Алиса", text: "Обсудили перенос.")
        seg.audioFile = audioName
        seg.embedding = [0.9, 0.8, 0.7]
        seg.embeddingDuration = 3.0
        seg.speakerEvidenceIsMixed = true
        seg.independentRecognitionLanguage = true
        meeting.segments = [seg]
        try library.save(meeting)

        let controller = MCPSnapshotSyncController(library: library, store: store, coalescingDelay: 0)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: true))

        // Verify raw JSON on disk has strict allowlist and zero private fields.
        let stateData = try Data(contentsOf: store.stateURL)
        let stateText = String(decoding: stateData, as: UTF8.self)
        XCTAssertFalse(stateText.contains("SecretVault"))
        XCTAssertFalse(stateText.contains("SecretGlossaryTerm"))
        XCTAssertFalse(stateText.contains("private-path.caf"))
        XCTAssertFalse(stateText.contains("secret-mic.caf"))
        XCTAssertFalse(stateText.contains("voices"))

        let objectURLs = try FileManager.default.contentsOfDirectory(at: store.objectsDirectory, includingPropertiesForKeys: nil)
        let meetingObjectURL = try XCTUnwrap(objectURLs.first { $0.lastPathComponent.hasPrefix("m-\(meeting.id.uuidString)-") })
        let meetingRaw = try Data(contentsOf: meetingObjectURL)
        let meetingJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: meetingRaw) as? [String: Any])
        let allowedMeetingKeys: Set<String> = [
            "id", "title", "date", "duration", "status", "source",
            "processingStatus", "folderID", "notes", "liveCommittedUntil",
            "audioAvailability", "segments"
        ]
        XCTAssertTrue(Set(meetingJSON.keys).isSubset(of: allowedMeetingKeys))
        XCTAssertEqual(meetingJSON["processingStatus"] as? String, "failed")

        let rawSegments = try XCTUnwrap(meetingJSON["segments"] as? [[String: Any]])
        let rawSegmentKeys = Set(try XCTUnwrap(rawSegments.first).keys)
        XCTAssertEqual(rawSegmentKeys, ["id", "start", "end", "speaker", "text", "audioAvailability"])

        let meetingRawText = String(decoding: meetingRaw, as: UTF8.self)
        for forbidden in ["audioFiles", "audioOffsets", "audioArchive", "audioFile", "embedding", "deletedAt", "private-path.caf", "secret-mic.caf", "SecretVault", "SecretGlossaryTerm", "voice-sample.caf"] {
            XCTAssertFalse(meetingRawText.contains(forbidden), "Unexpected leaked token: \(forbidden)")
        }

        // Verify search_meetings uses notes for matching without returning notes in responses.
        let handler = MCPHandler(snapshotStore: store)
        let searchResult = try payload(using: handler, tool: "search_meetings", arguments: ["query": "NDA-42"])
        XCTAssertEqual(searchResult["total"] as? Int, 1)
        let searchText = String(decoding: try JSONSerialization.data(withJSONObject: searchResult), as: UTF8.self)
        XCTAssertFalse(searchText.contains("NDA-42"))
        XCTAssertFalse(searchText.contains("notes"))

        let readResult = try payload(using: handler, tool: "read_transcript", arguments: ["meeting_id": meeting.id.uuidString])
        let readText = String(decoding: try JSONSerialization.data(withJSONObject: readResult), as: UTF8.self)
        XCTAssertFalse(readText.contains("NDA-42"))
        XCTAssertFalse(readText.contains("private-path.caf"))
        XCTAssertFalse(readText.contains("secret-mic.caf"))
    }

    func testSnapshotParityAcrossAllFiveToolsStatusesAudioAndTrash() throws {
        let folderA = MeetingFolder(name: "Проект А")
        let folderB = MeetingFolder(name: "Проект Б")
        let emptyFolder = MeetingFolder(name: "Пустая")
        try library.saveFolders([folderB, folderA, emptyFolder])

        // 1. Ready meeting with available audio on both mic and remote.
        try Data([1, 2, 3, 4]).write(to: library.audioURL("m1-mic.caf"))
        try Data([1, 2, 3, 4]).write(to: library.audioURL("m1-remote.caf"))
        var m1 = Meeting(title: "Релиз сервиса", source: "Толк")
        m1.date = ISO8601DateFormatter().date(from: "2026-11-05T10:00:00Z")!.addingTimeInterval(0.123457)
        m1.duration = 120
        m1.status = .ready
        m1.folderID = folderA.id
        m1.notes = "Важный релиз"
        m1.audioFiles = ["m1-mic.caf", "m1-remote.caf"]
        var s1a = TranscriptSegment(start: 0, end: 5, speaker: "Я", text: "Срок релиза в пятницу.")
        s1a.audioFile = "m1-mic.caf"
        var s1b = TranscriptSegment(start: 6, end: 12, speaker: "Анна", text: "Проверю бюджет и выкладку.")
        s1b.audioFile = "m1-remote.caf"
        var s1c = TranscriptSegment(start: 14, end: 18, speaker: "Спикер 1", text: "Бюджет релиза согласован.")
        m1.segments = [s1a, s1b, s1c]
        try library.save(m1)

        // 2. Stopped live draft with partial audio.
        try Data([1, 2]).write(to: library.audioURL("m2-mic.caf"))
        var m2 = Meeting(title: "Черновик синка", source: "Zoom")
        m2.date = ISO8601DateFormatter().date(from: "2026-11-05T09:00:00Z")!
        m2.duration = 60
        m2.status = .failed
        m2.error = TranscriptionStatus.stoppedMessage
        m2.liveCommittedUntil = 18
        m2.folderID = folderA.id
        m2.audioFiles = ["m2-mic.caf", "m2-remote.caf"]
        m2.segments = [
            TranscriptSegment(start: 0, end: 4, speaker: "Я", text: "Привет."),
            TranscriptSegment(start: 5, end: 10, speaker: "Борис", text: "Релиз без задержек.")
        ]
        try library.save(m2)

        // 3. Interrupted with missing audio.
        var m3 = Meeting(title: "Импорт аудио", source: "Аудиофайл")
        m3.date = ISO8601DateFormatter().date(from: "2026-11-04T15:00:00Z")!
        m3.duration = 30
        m3.status = .failed
        m3.error = TranscriptionStatus.interruptedMessage
        m3.folderID = folderB.id
        m3.audioFiles = ["missing.caf"]
        m3.segments = [TranscriptSegment(start: 0, end: 3, speaker: "Анна", text: "Запись прервалась.")]
        try library.save(m3)

        // 4. Failed with no audio references.
        var m4 = Meeting(title: "Сбойная встреча", source: "Zoom")
        m4.date = ISO8601DateFormatter().date(from: "2026-11-03T15:00:00Z")!
        m4.duration = 15
        m4.status = .failed
        m4.error = "Сырой сбой с путём /tmp/audio.caf"
        m4.audioFiles = []
        m4.segments = []
        try library.save(m4)

        // 5. Trashed meeting in folder B.
        var trashed = Meeting(title: "Удалённая встреча", source: "Zoom")
        trashed.date = ISO8601DateFormatter().date(from: "2026-11-05T11:00:00Z")!
        trashed.folderID = folderB.id
        trashed.deletedAt = Date()
        trashed.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Секрет корзины релиз")]
        try library.save(trashed)

        let controller = MCPSnapshotSyncController(library: library, store: store, coalescingDelay: 0)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: false))

        let libHandler = MCPHandler(library: library)
        _ = libHandler.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize"])
        let snapHandler = MCPHandler(snapshotStore: store)

        // Compare tools/list.
        let libTools = try XCTUnwrap(libHandler.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])?["result"] as? [String: Any])
        let snapTools = try XCTUnwrap(snapHandler.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])?["result"] as? [String: Any])
        XCTAssertEqual(NSDictionary(dictionary: libTools), NSDictionary(dictionary: snapTools))

        // Compare all 5 tools.
        let toolInvocations: [(String, [String: Any])] = [
            ("list_folders", [:]),
            ("list_meetings", [:]),
            ("list_meetings", ["folder_id": folderA.id.uuidString, "limit": 1, "offset": 1]),
            ("list_meetings", ["date_from": "2026-11-05T10:00:00.123456Z", "date_to": "2026-11-05T10:00:00.123458Z"]),
            ("search_meetings", ["query": "Важный релиз"]),
            ("search_meetings", ["query": "релиз", "speaker": "анна"]),
            ("search_transcripts", ["query": "релиз бюджет", "mode": "all_words", "context": 1]),
            ("search_transcripts", ["query": "срок релиза", "mode": "exact_phrase", "context": 0]),
            ("read_transcript", ["meeting_id": m1.id.uuidString, "offset": 1, "limit": 2]),
            ("read_transcript", ["meeting_id": m2.id.uuidString]),
            ("read_transcript", ["meeting_id": m3.id.uuidString]),
            ("read_transcript", ["meeting_id": m4.id.uuidString])
        ]
        for (tool, args) in toolInvocations {
            let expected = try payload(using: libHandler, tool: tool, arguments: args)
            let actual = try payload(using: snapHandler, tool: tool, arguments: args)
            XCTAssertEqual(NSDictionary(dictionary: expected), NSDictionary(dictionary: actual), "Mismatch for \(tool) \(args)")
        }

        // Verify computeAudioAvailability handles duplicates and missing track bindings cleanly.
        var dupMeeting = m1
        dupMeeting.audioFiles = ["m1-mic.caf", "m1-mic.caf"]
        let dupAvailability = TranscriptEvidence.computeAudioAvailability(for: dupMeeting, library: library)
        XCTAssertEqual(dupAvailability.meeting, .available)
        XCTAssertEqual(dupAvailability.segments[s1a.id], .available)
        XCTAssertEqual(dupAvailability.segments[s1b.id], .missing)

        // Trashed meeting returns "Meeting is in Trash".
        let trashedReply = try XCTUnwrap(snapHandler.handle([
            "jsonrpc": "2.0", "id": 9, "method": "tools/call",
            "params": ["name": "read_transcript", "arguments": ["meeting_id": trashed.id.uuidString]]
        ]))
        XCTAssertEqual((trashedReply["error"] as? [String: Any])?["message"] as? String, "Meeting is in Trash")

        // Purging trashed meeting removes its UUID from trashedMeetingIDs and returns "Meeting not found".
        try library.purgeTrashed(trashed.id)
        controller.flush()
        let stateAfterPurge = try JSONDecoder().decode(MCPSnapshotState.self, from: Data(contentsOf: store.stateURL))
        XCTAssertFalse(stateAfterPurge.trashedMeetingIDs.contains(trashed.id.uuidString))

        let purgedReply = try XCTUnwrap(snapHandler.handle([
            "jsonrpc": "2.0", "id": 10, "method": "tools/call",
            "params": ["name": "read_transcript", "arguments": ["meeting_id": trashed.id.uuidString]]
        ]))
        XCTAssertEqual((purgedReply["error"] as? [String: Any])?["message"] as? String, "Meeting not found")
    }

    func testThreePhaseCommitGateRejectsMidFlightRevokeAndTrash() throws {
        var meeting = Meeting(title: "Синк", source: "Zoom")
        meeting.status = .ready
        meeting.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Анна", text: "Конфиденциальный текст")]
        try library.save(meeting)

        let controller = MCPSnapshotSyncController(library: library, store: store, coalescingDelay: 0)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: false))
        let handler = MCPHandler(snapshotStore: store)

        // Warm cache.
        _ = try payload(using: handler, tool: "list_meetings")
        XCTAssertGreaterThan(store.cacheCounts.meetings, 0)

        // 1. Revoke mid-flight (between Phase 2 and Phase 3 commit gate).
        let triggeredRevoke = LockedBox(false)
        store.setBeforeCommitGateHook { [controller, triggeredRevoke] in
            let shouldRun = triggeredRevoke.withLock { flag -> Bool in
                let first = !flag
                flag = true
                return first
            }
            if shouldRun {
                controller.setEnabled(false)
            }
        }

        var committedResponse: [String: Any]?
        handler.handleCommitted([
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "list_meetings", "arguments": [:]]
        ]) { response in
            committedResponse = response
        }
        store.setBeforeCommitGateHook(nil)

        let revokeError = try XCTUnwrap(committedResponse?["error"] as? [String: Any])
        XCTAssertEqual(revokeError["code"] as? Int, -32001)
        XCTAssertEqual(revokeError["message"] as? String, "MCP отключён в настройках Pisa")
        XCTAssertNil(committedResponse?["result"])

        // Verify full cleanup of Objects, Staging, and in-memory cache; lock file preserved.
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.lockURL.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.objectsDirectory.path).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.stagingDirectory.path).isEmpty)
        XCTAssertEqual(store.cacheCounts.meetings, 0)
        XCTAssertEqual(store.cacheCounts.folders, 0)

        // 2. Re-enable and test mid-flight trash during search_meetings.
        let lib = try XCTUnwrap(library)
        var prefs = try lib.preferences()
        prefs.mcpEnabled = true
        try lib.savePreferences(prefs)
        XCTAssertTrue(controller.reconcile(library: lib, analyticsEnabled: false))

        let triggeredTrash = LockedBox(false)
        store.setBeforeCommitGateHook { [lib, controller, meeting, triggeredTrash] in
            let shouldRun = triggeredTrash.withLock { flag -> Bool in
                let first = !flag
                flag = true
                return first
            }
            if shouldRun {
                var trashed = meeting
                trashed.deletedAt = Date()
                try? lib.save(trashed)
                controller.flush()
            }
        }

        var searchAfterTrash: [String: Any]?
        handler.handleCommitted([
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "search_meetings", "arguments": ["query": "Конфиденциальный"]]
        ]) { response in
            searchAfterTrash = response
        }
        store.setBeforeCommitGateHook(nil)

        let trashError = try XCTUnwrap(searchAfterTrash?["error"] as? [String: Any])
        XCTAssertEqual(trashError["code"] as? Int, -32602)
        XCTAssertEqual(trashError["message"] as? String, "Meeting is in Trash")
        XCTAssertNil(searchAfterTrash?["result"])

        let state = try JSONDecoder().decode(MCPSnapshotState.self, from: Data(contentsOf: store.stateURL))
        XCTAssertNil(state.meetings[meeting.id.uuidString])
        XCTAssertTrue(state.trashedMeetingIDs.contains(meeting.id.uuidString))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.objectsDirectory.path)
            .filter { $0.hasPrefix("m-\(meeting.id.uuidString)-") }.isEmpty)
    }

    func testStaleLiveSaveAfterTrashDoesNotResurrectMeetingAndPrunesCache() throws {
        let controller = MCPSnapshotSyncController(library: library, store: store, coalescingDelay: 0.15)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: false))

        var active = Meeting(title: "Активная запись", source: "Толк")
        active.status = .ready
        active.segments = [TranscriptSegment(start: 0, end: 4, speaker: "Я", text: "Версия 1")]
        try library.save(active)
        Thread.sleep(forTimeInterval: 0.25)
        controller.flush()

        let handler = MCPHandler(snapshotStore: store)
        _ = try payload(using: handler, tool: "list_meetings")
        XCTAssertEqual(store.cacheCounts.meetings, 1)

        // Updating meeting replaces object in Objects/ and prunes obsolete object from cache.
        active.title = "Активная запись (обновлено)"
        try library.save(active)
        Thread.sleep(forTimeInterval: 0.25)
        controller.flush()
        _ = try payload(using: handler, tool: "list_meetings")
        XCTAssertEqual(store.cacheCounts.meetings, 1)

        var liveMeeting = Meeting(title: "Живая запись", source: "Толк")
        liveMeeting.status = .processing
        liveMeeting.liveCommittedUntil = 5
        liveMeeting.segments = [TranscriptSegment(start: 0, end: 5, speaker: "Я", text: "Первая реплика")]
        try library.save(liveMeeting)

        // Trash shortly after live save while coalesced write is pending.
        var trashed = liveMeeting
        trashed.deletedAt = Date()
        try library.save(trashed)

        // Wait past coalescing window and flush.
        Thread.sleep(forTimeInterval: 0.25)
        controller.flush()

        let state = try JSONDecoder().decode(MCPSnapshotState.self, from: Data(contentsOf: store.stateURL))
        XCTAssertNil(state.meetings[liveMeeting.id.uuidString])
        XCTAssertTrue(state.trashedMeetingIDs.contains(liveMeeting.id.uuidString))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.objectsDirectory.path)
            .filter { $0.hasPrefix("m-\(liveMeeting.id.uuidString)-") }.isEmpty)
    }

    func testConcurrentReadersAndRevokeBarrierGuaranteesZeroProtectedResponsesAfterReturn() throws {
        for index in 0..<5 {
            var meeting = Meeting(title: "Параллельная встреча \(index)", source: "Zoom")
            meeting.status = .ready
            meeting.segments = [TranscriptSegment(start: 0, end: 3, speaker: "Анна", text: "Текст \(index)")]
            try library.save(meeting)
        }

        let controller = MCPSnapshotSyncController(library: library, store: store, coalescingDelay: 0)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: true))
        let handler = MCPHandler(snapshotStore: store)

        let unexpectedErrors = LockedBox<[String]>([])
        let stopReaders = LockedBox(false)
        let readsCompleted = LockedBox(0)
        let warmupReached = DispatchSemaphore(value: 0)
        let warmupSignaled = LockedBox(false)
        let group = DispatchGroup()

        for worker in 0..<4 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                while !stopReaders.value {
                    guard let reply = handler.handle([
                        "jsonrpc": "2.0", "id": worker, "method": "tools/call",
                        "params": ["name": "list_meetings", "arguments": [:]]
                    ]) else {
                        unexpectedErrors.withLock { $0.append("Nil reply") }
                        continue
                    }
                    if let error = reply["error"] as? [String: Any] {
                        if error["code"] as? Int != -32001 {
                            unexpectedErrors.withLock { $0.append("Unexpected error code: \(error)") }
                        }
                    } else if let result = reply["result"] as? [String: Any] {
                        if result["isError"] as? Bool != false {
                            unexpectedErrors.withLock { $0.append("Unexpected isError result: \(result)") }
                        }
                    } else {
                        unexpectedErrors.withLock { $0.append("Malformed reply: \(reply)") }
                    }
                    let count = readsCompleted.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if count >= 16 {
                        let shouldSignal = warmupSignaled.withLock { signaled -> Bool in
                            guard !signaled else { return false }
                            signaled = true
                            return true
                        }
                        if shouldSignal {
                            warmupReached.signal()
                        }
                    }
                    // Yield briefly so 4 tight readers do not saturate 3-core CI VMs ahead of the barrier.
                    Thread.sleep(forTimeInterval: 0.0005)
                }
            }
        }

        _ = warmupReached.wait(timeout: .now() + 2)
        Thread.sleep(forTimeInterval: 0.02)
        controller.setEnabled(false)

        // Immediately after setEnabled(false) returns, every read across threads must fail closed with -32001.
        let postRevokeGroup = DispatchGroup()
        for worker in 0..<4 {
            postRevokeGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { postRevokeGroup.leave() }
                for iteration in 0..<10 {
                    let reply = handler.handle([
                        "jsonrpc": "2.0", "id": 100 + worker * 10 + iteration, "method": "tools/call",
                        "params": ["name": "list_meetings", "arguments": [:]]
                    ])
                    let code = (reply?["error"] as? [String: Any])?["code"] as? Int
                    if code != -32001 {
                        unexpectedErrors.withLock { $0.append("Post-revoke leak: \(String(describing: reply))") }
                    }
                }
            }
        }
        postRevokeGroup.wait()
        stopReaders.withLock { $0 = true }
        group.wait()

        XCTAssertTrue(unexpectedErrors.value.isEmpty, unexpectedErrors.value.joined(separator: "; "))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.objectsDirectory.path).isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.stagingDirectory.path).isEmpty)
        XCTAssertEqual(store.cacheCounts.meetings, 0)
        XCTAssertEqual(store.cacheCounts.folders, 0)
    }

    func testMarkUnhealthyFailsClosedUntilNextReconcile() throws {
        var meeting = Meeting(title: "Встреча", source: "Zoom")
        meeting.status = .ready
        try library.save(meeting)

        let controller = MCPSnapshotSyncController(library: library, store: store, coalescingDelay: 0)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: false))
        let handler = MCPHandler(snapshotStore: store)
        _ = try payload(using: handler, tool: "list_meetings")
        XCTAssertGreaterThan(store.cacheCounts.meetings, 0)

        try store.markUnhealthy()
        XCTAssertEqual(store.cacheCounts.meetings, 0)

        let listReply = try XCTUnwrap(handler.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/list"]))
        let listError = try XCTUnwrap(listReply["error"] as? [String: Any])
        XCTAssertEqual(listError["code"] as? Int, -32603)
        let listMessage = try XCTUnwrap(listError["message"] as? String)
        XCTAssertFalse(listMessage.contains(snapshotRoot.path))
        XCTAssertFalse(listMessage.contains("Файлы и папки"))

        let callReply = try XCTUnwrap(handler.handle([
            "jsonrpc": "2.0", "id": 2, "method": "tools/call",
            "params": ["name": "list_meetings", "arguments": [:]]
        ]))
        let callResult = try XCTUnwrap(callReply["result"] as? [String: Any])
        XCTAssertEqual(callResult["isError"] as? Bool, true)
        XCTAssertNil(callResult["structuredContent"])

        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: false))
        let recovered = try payload(using: handler, tool: "list_meetings")
        XCTAssertEqual(recovered["total"] as? Int, 1)
    }

    func testSnapshotAnalyticsSpoolPreservesStableLockInodeAndChecksSnapshotState() throws {
        let controller = MCPSnapshotSyncController(library: library, store: store, coalescingDelay: 0)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: true))

        let spool = MCPAnalyticsSpool(root: snapshotRoot, useSnapshotState: true)
        let lockPath = snapshotRoot.appendingPathComponent("analytics.lock").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockPath))
        let initialInode = (try FileManager.default.attributesOfItem(atPath: lockPath)[.systemFileNumber] as? NSNumber)?.uint64Value

        try spool.record(.listMeetings, succeeded: true)
        let firstItems = try spool.drain(accept: { _ in false })
        XCTAssertEqual(firstItems.count, 1)
        try spool.acknowledge(Set(firstItems.map(\.id)))
        XCTAssertTrue(try spool.drain().isEmpty)

        // Disabling analytics in state.json prevents recording even if enabled marker exists.
        controller.setAnalyticsEnabled(false)
        controller.flush()
        try Data().write(to: snapshotRoot.appendingPathComponent("MCPAnalytics/enabled"), options: .atomic)
        try spool.record(.searchMeetings)
        XCTAssertTrue(try spool.drain().isEmpty)

        // Revoking wipes analytics events while keeping analytics.lock inode intact.
        controller.setEnabled(false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockPath))
        let afterRevokeInode = (try FileManager.default.attributesOfItem(atPath: lockPath)[.systemFileNumber] as? NSNumber)?.uint64Value
        XCTAssertEqual(initialInode, afterRevokeInode)
        try spool.record(.listFolders)
        XCTAssertTrue(try spool.drain().isEmpty)

        // Re-enabling works on the exact same lock inode.
        var prefs = try library.preferences()
        prefs.mcpEnabled = true
        try library.savePreferences(prefs)
        XCTAssertTrue(controller.reconcile(library: library, analyticsEnabled: true))
        let afterReenableInode = (try FileManager.default.attributesOfItem(atPath: lockPath)[.systemFileNumber] as? NSNumber)?.uint64Value
        XCTAssertEqual(initialInode, afterReenableInode)
        try spool.record(.readTranscript, succeeded: false)
        let reenabledItems = try spool.drain()
        XCTAssertEqual(reenabledItems.map(\.call), [.init(tool: .readTranscript, succeeded: false)])
    }

    func testLibraryMutationObserverFiresOnlyAfterDiskWrite() throws {
        let events = LockedBox<[String]>([])
        library.setMutationObserver { mutation in
            let event: String
            switch mutation {
            case .meetingSaved(let m): event = "saved:\(m.id.uuidString)"
            case .meetingDeleted(let id): event = "deleted:\(id.uuidString)"
            case .meetingsUpdated(let ms): event = "updated:\(ms.count)"
            case .foldersSaved(let fs): event = "folders:\(fs.count)"
            case .preferencesSaved(let p): event = "prefs:\(p.mcpEnabled)"
            case .audioRemoved(let m): event = "audioRemoved:\(m.id.uuidString)"
            }
            events.withLock { $0.append(event) }
        }

        let folder = MeetingFolder(name: "Папка")
        try library.saveFolders([folder])

        try Data([1, 2, 3]).write(to: library.audioURL("remove-me.caf"))
        var m = Meeting(title: "Тест", source: "Zoom")
        m.folderID = folder.id
        m.audioFiles = ["remove-me.caf"]
        try library.save(m)
        _ = try library.clearFolder(folder.id, for: [m.id])

        // Failed purge (not in trash) must NOT notify.
        XCTAssertThrowsError(try library.purgeTrashed(m.id))
        XCTAssertEqual(events.value, [
            "folders:1",
            "saved:\(m.id.uuidString)",
            "updated:1"
        ])

        let audioResult = try library.removeAudio(from: m, names: ["remove-me.caf"])
        m = audioResult.meeting
        m.deletedAt = Date()
        try library.save(m)
        try library.purgeTrashed(m.id)
        XCTAssertEqual(events.value, [
            "folders:1",
            "saved:\(m.id.uuidString)",
            "updated:1",
            "audioRemoved:\(m.id.uuidString)",
            "saved:\(m.id.uuidString)",
            "deleted:\(m.id.uuidString)"
        ])
    }
}
