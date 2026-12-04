import XCTest
@testable import PisaCore

final class LibraryStorageTests: XCTestCase {
    func testStorageCountsLocalFilesAndIgnoresSymlinks() throws {
        let library = try temporaryLibrary()
        let models = library.root.appendingPathComponent("Models/Qwen", isDirectory: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
        let model = models.appendingPathComponent("weights")
        try writeFile(to: model)
        let audio = try library.audioURL("meeting.caf")
        try writeFile(to: audio)
        try FileManager.default.createSymbolicLink(at: library.audioURL("linked.caf"), withDestinationURL: model)
        let meeting = try saveMeeting(in: library, date: .distantPast, files: ["meeting.caf"])
        let json = library.meetingsDirectory.appendingPathComponent(meeting.id.uuidString + ".json")

        let storage = try library.storageUsage()
        XCTAssertEqual(storage.audioFiles, ["meeting.caf": try allocatedBytes(audio)])
        XCTAssertEqual(storage.audioBytes, try allocatedBytes(audio))
        XCTAssertEqual(storage.meetingBytes, try allocatedBytes(json))
        XCTAssertEqual(storage.otherBytes, try allocatedBytes(model))
    }

    func testCleanupOnlySelectsOlderFinishedMeetingsWithTextAndUnsharedAudio() throws {
        let library = try temporaryLibrary()
        let cutoff = Date(timeIntervalSince1970: 10_000)
        let old = cutoff.addingTimeInterval(-1)
        let ready = try saveMeeting(in: library, date: old, files: ["old.caf", "clean.caf", "shared.caf"])
        let new = try saveMeeting(in: library, date: cutoff, files: ["recent.caf", "shared.caf"])
        let pending = try saveMeeting(in: library, date: old, files: ["pending.caf"], status: .processing)
        let empty = try saveMeeting(in: library, date: old, files: ["empty.caf"], text: "")
        let queued = try saveMeeting(in: library, date: old, files: ["queued.caf"])
        for file in Set([ready, new, pending, empty, queued].flatMap(\.audioFiles)) {
            try writeFile(to: library.audioURL(file))
        }

        let usage = try library.storageUsage()
        let plan = usage.cleanupPlan(olderThan: cutoff, meetings: [ready, new, pending, empty, queued], excluding: [queued.id])
        XCTAssertEqual(plan.filesByMeeting, [ready.id: ["old.caf", "clean.caf"]])
        XCTAssertEqual(plan.bytes, try allocatedBytes(library.audioURL("old.caf")) + allocatedBytes(library.audioURL("clean.caf")))
    }

    func testRemovalKeepsTranscriptAndCanReconcileMissingFilesOnRetry() throws {
        let library = try temporaryLibrary()
        let meeting = try saveMeeting(in: library, date: .distantPast, files: ["gone.caf", "keep.caf", "shared.caf", "delete.caf", "directory.caf"])
        let removable = try library.audioURL("delete.caf")
        let retained = try library.audioURL("keep.caf")
        try writeFile(to: removable)
        try writeFile(to: retained)
        let shared = try library.audioURL("shared.caf")
        try writeFile(to: shared)
        let directory = try library.audioURL("directory.caf")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let expectedBytes = try allocatedBytes(removable)

        let result = try library.removeAudio(from: meeting, names: ["gone.caf", "shared.caf", "delete.caf", "directory.caf"],
                                             keepingFiles: ["shared.caf"])
        XCTAssertEqual(result.bytes, expectedBytes)
        XCTAssertEqual(result.failedFiles, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: removable.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: shared.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))

        var expected = meeting
        expected.audioFiles = ["keep.caf", "directory.caf"]
        expected.audioOffsets = ["keep.caf": 3, "directory.caf": 3]
        XCTAssertEqual(try library.read(meeting.id), expected)
        XCTAssertEqual(result.meeting, expected)

        XCTAssertThrowsError(try library.removeAudio(from: meeting, names: ["keep.caf"]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
    }

    func testAudioSizeAddsDistinctTracksAndHandlesMissingFiles() throws {
        let library = try temporaryLibrary()
        var meeting = Meeting(title: "Test", source: "Test")
        try Data(repeating: 1, count: 1_500).write(to: library.audioURL("mic.caf"))
        try Data(repeating: 2, count: 2_500).write(to: library.audioURL("remote.caf"))
        meeting.audioFiles = ["mic.caf", "remote.caf", "mic.caf"]
        XCTAssertEqual(library.audioSize(for: meeting), 4_000)
        meeting.audioFiles.append("missing.caf")
        XCTAssertNil(library.audioSize(for: meeting))
    }

    func testAudioFileReferenceSnapshotProtectsSharedAndTrashedMeetings() throws {
        let library = try temporaryLibrary()
        let target = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["target-only.caf", "shared-active.caf", "shared-trashed.caf"]
        )
        let activeSharing = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["shared-active.caf", "active-only.caf"]
        )
        let trashed = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["shared-trashed.caf", "trashed-only.caf"],
            deletedAt: Date(timeIntervalSince1970: 5_000)
        )
        for file in Set([target, activeSharing, trashed].flatMap(\.audioFiles)) {
            try writeFile(to: library.audioURL(file))
        }

        let targetOnlyURL = try library.audioURL("target-only.caf")
        let sharedActiveURL = try library.audioURL("shared-active.caf")
        let sharedTrashedURL = try library.audioURL("shared-trashed.caf")
        let activeOnlyURL = try library.audioURL("active-only.caf")
        let trashedOnlyURL = try library.audioURL("trashed-only.caf")
        let expectedBytes = try allocatedBytes(targetOnlyURL)

        let snapshot = try library.audioFileReferenceSnapshot()
        XCTAssertFalse(snapshot.protectsAllCandidates)
        XCTAssertEqual(
            snapshot.protectedFiles(
                excluding: target.id,
                candidates: ["target-only.caf", "shared-active.caf", "shared-trashed.caf"]
            ),
            ["shared-active.caf", "shared-trashed.caf"]
        )

        let result = try library.removeAudio(
            from: target,
            names: Set(target.audioFiles),
            referenceSnapshot: snapshot
        )
        XCTAssertEqual(result.bytes, expectedBytes)
        XCTAssertEqual(result.failedFiles, 0)
        XCTAssertTrue(result.meeting.audioFiles.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetOnlyURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedActiveURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedTrashedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: activeOnlyURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashedOnlyURL.path))
    }

    func testAudioFileReferenceSnapshotProtectsAllCandidatesOnCorruptMeetingFile() throws {
        let library = try temporaryLibrary()
        let meeting = try saveMeeting(in: library, date: .distantPast, files: ["protected.caf"])
        let protectedURL = try library.audioURL("protected.caf")
        try writeFile(to: protectedURL)
        try Data("{corrupt".utf8).write(
            to: library.meetingsDirectory.appendingPathComponent("corrupt.json")
        )

        let snapshot = try library.audioFileReferenceSnapshot()
        XCTAssertTrue(snapshot.protectsAllCandidates)
        XCTAssertEqual(
            snapshot.protectedFiles(excluding: meeting.id, candidates: ["protected.caf"]),
            ["protected.caf"]
        )

        let result = try library.removeAudio(from: meeting, names: ["protected.caf"])
        XCTAssertEqual(result.bytes, 0)
        XCTAssertEqual(result.failedFiles, 1)
        XCTAssertEqual(result.meeting.audioFiles, ["protected.caf"])
        XCTAssertEqual(try library.read(meeting.id).audioFiles, ["protected.caf"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedURL.path))
    }

    func testAudioFileReferenceSnapshotHandlesPartialMeetingMissingSegments() throws {
        let library = try temporaryLibrary()
        let meeting = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["shared-partial.caf", "unrelated.caf"]
        )
        let sharedURL = try library.audioURL("shared-partial.caf")
        let unrelatedURL = try library.audioURL("unrelated.caf")
        try writeFile(to: sharedURL)
        try writeFile(to: unrelatedURL)
        let expectedBytes = try allocatedBytes(unrelatedURL)

        let partialID = UUID()
        let partialPayload: [String: Any] = [
            "id": partialID.uuidString,
            "audioFiles": ["shared-partial.caf"]
        ]
        let partialData = try JSONSerialization.data(withJSONObject: partialPayload)
        try partialData.write(
            to: library.meetingsDirectory.appendingPathComponent(partialID.uuidString + ".json")
        )

        let snapshot = try library.audioFileReferenceSnapshot()
        XCTAssertFalse(snapshot.protectsAllCandidates)
        XCTAssertEqual(
            snapshot.protectedFiles(excluding: meeting.id, candidates: ["shared-partial.caf", "unrelated.caf"]),
            ["shared-partial.caf"]
        )

        let result = try library.removeAudio(
            from: meeting,
            names: ["shared-partial.caf", "unrelated.caf"],
            referenceSnapshot: snapshot
        )
        XCTAssertEqual(result.bytes, expectedBytes)
        XCTAssertEqual(result.failedFiles, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unrelatedURL.path))
    }

    func testAudioFileReferenceSnapshotFallbackEdgeCases() throws {
        let library = try temporaryLibrary()
        let meeting = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["ownerless.caf", "deletable.caf"]
        )
        let ownerlessURL = try library.audioURL("ownerless.caf")
        let deletableURL = try library.audioURL("deletable.caf")
        try writeFile(to: ownerlessURL)
        try writeFile(to: deletableURL)

        try Data().write(to: library.meetingsDirectory.appendingPathComponent("empty.json"))
        let ownerlessData = try JSONSerialization.data(withJSONObject: ["audioFiles": ["ownerless.caf"]])
        try ownerlessData.write(to: library.meetingsDirectory.appendingPathComponent("ownerless.json"))

        let snapshot = try library.audioFileReferenceSnapshot()
        XCTAssertFalse(snapshot.protectsAllCandidates)
        XCTAssertEqual(
            snapshot.protectedFiles(excluding: meeting.id, candidates: ["ownerless.caf", "deletable.caf"]),
            ["ownerless.caf"]
        )

        let malformedAudioFiles = try JSONSerialization.data(withJSONObject: [
            "id": UUID().uuidString,
            "audioFiles": "not-an-array"
        ])
        try malformedAudioFiles.write(to: library.meetingsDirectory.appendingPathComponent("malformed-audio.json"))

        let conservativeSnapshot = try library.audioFileReferenceSnapshot()
        XCTAssertTrue(conservativeSnapshot.protectsAllCandidates)
        XCTAssertEqual(
            conservativeSnapshot.protectedFiles(excluding: meeting.id, candidates: ["ownerless.caf", "deletable.caf"]),
            ["ownerless.caf", "deletable.caf"]
        )
    }

    func testPurgeTrashedWithSnapshotRemovesSharedAudioOnlyWhenLastTrashedOwnerPurged() throws {
        let library = try temporaryLibrary()
        let trashDate = Date(timeIntervalSince1970: 5_000)
        _ = try saveMeeting(in: library, date: .distantPast, files: ["shared-active.caf"])
        let trashed1 = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["shared-trash.caf", "shared-active.caf", "only-one.caf"],
            deletedAt: trashDate
        )
        let trashed2 = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["shared-trash.caf", "only-two.caf"],
            deletedAt: trashDate
        )

        let sharedActiveURL = try library.audioURL("shared-active.caf")
        let sharedTrashURL = try library.audioURL("shared-trash.caf")
        let onlyOneURL = try library.audioURL("only-one.caf")
        let onlyTwoURL = try library.audioURL("only-two.caf")
        for url in [sharedActiveURL, sharedTrashURL, onlyOneURL, onlyTwoURL] {
            try writeFile(to: url)
        }

        var snapshot = try library.audioFileReferenceSnapshot()
        try library.purgeTrashed(trashed1.id, referenceSnapshot: snapshot)

        XCTAssertFalse(FileManager.default.fileExists(atPath: onlyOneURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedTrashURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedActiveURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: onlyTwoURL.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: library.meetingsDirectory.appendingPathComponent(trashed1.id.uuidString + ".json").path
        ))

        snapshot.removeOwner(trashed1.id)
        try library.purgeTrashed(trashed2.id, referenceSnapshot: snapshot)

        XCTAssertFalse(FileManager.default.fileExists(atPath: onlyTwoURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedTrashURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedActiveURL.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: library.meetingsDirectory.appendingPathComponent(trashed2.id.uuidString + ".json").path
        ))
    }

    func testPurgeTrashedWithSnapshotProtectsAudioOnCorruptMeetingFile() throws {
        let library = try temporaryLibrary()
        let trashed = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["protected.caf"],
            deletedAt: Date(timeIntervalSince1970: 5_000)
        )
        let protectedURL = try library.audioURL("protected.caf")
        try writeFile(to: protectedURL)
        try Data("{corrupt".utf8).write(
            to: library.meetingsDirectory.appendingPathComponent("corrupt.json")
        )

        let snapshot = try library.audioFileReferenceSnapshot()
        XCTAssertTrue(snapshot.protectsAllCandidates)

        try library.purgeTrashed(trashed.id, referenceSnapshot: snapshot)

        XCTAssertFalse(FileManager.default.fileExists(
            atPath: library.meetingsDirectory.appendingPathComponent(trashed.id.uuidString + ".json").path
        ))
        XCTAssertTrue(FileManager.default.fileExists(atPath: protectedURL.path))
    }

    private func temporaryLibrary() throws -> MeetingLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return try MeetingLibrary(root: root)
    }

    private func saveMeeting(in library: MeetingLibrary, date: Date, files: [String],
                             status: MeetingStatus = .ready, text: String = "Текст",
                             deletedAt: Date? = nil) throws -> Meeting {
        var meeting = Meeting(title: "Встреча", source: "Test")
        meeting.date = date
        meeting.status = status
        meeting.audioFiles = files
        meeting.audioOffsets = Dictionary(uniqueKeysWithValues: files.map { ($0, 3) })
        meeting.notes = "Заметки"
        meeting.folderID = UUID()
        meeting.deletedAt = deletedAt
        var segment = TranscriptSegment(start: 3, end: 4, speaker: "Я", text: text)
        segment.audioFile = files.first
        meeting.segments = [segment]
        try library.save(meeting)
        return meeting
    }

    private func writeFile(to url: URL) throws {
        try Data(repeating: 1, count: 8_192).write(to: url)
    }

    private func allocatedBytes(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey])
        return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
    }
}
