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

    func testInvalidStoredFileNamesAndAudioURLRejected() throws {
        let invalidNames = ["", ".", "..", "/", "a/b.wav", "a\\b.wav", "foo..bar.wav", "a\0b.wav"]
        for name in invalidNames {
            XCTAssertFalse(MeetingLibrary.isValidStoredFileName(name), "Expected invalid filename to be rejected: \(name.debugDescription)")
        }
        XCTAssertTrue(MeetingLibrary.isValidStoredFileName("track.wav"))

        let library = try temporaryLibrary()
        XCTAssertThrowsError(try library.audioURL("."))
        XCTAssertThrowsError(try library.audioURL("/"))
        XCTAssertEqual(try library.audioURL("track.wav").lastPathComponent, "track.wav")
    }

    func testPurgeTrashedSkipsSymlinksAndDirectoryEntries() throws {
        let library = try temporaryLibrary()
        let externalTarget = library.root.appendingPathComponent("external-target.caf")
        try writeFile(to: externalTarget)

        let symlinkURL = try library.audioURL("linked.caf")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: externalTarget)

        let ownAudioURL = try library.audioURL("trashed-own.caf")
        try writeFile(to: ownAudioURL)

        let siblingAudioURL = try library.audioURL("sibling.caf")
        try writeFile(to: siblingAudioURL)
        _ = try saveMeeting(in: library, date: .distantPast, files: ["sibling.caf"])

        let trashed = try saveMeeting(
            in: library,
            date: .distantPast,
            files: [".", "/", "linked.caf", "trashed-own.caf"],
            deletedAt: Date(timeIntervalSince1970: 5_000)
        )

        try library.purgeTrashed(trashed.id)

        XCTAssertTrue(FileManager.default.fileExists(atPath: externalTarget.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.audioDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingAudioURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ownAudioURL.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: library.meetingsDirectory.appendingPathComponent(trashed.id.uuidString + ".json").path
        ))

        let symlinkedLibrary = try temporaryLibrary()
        let targetFolder = symlinkedLibrary.root.appendingPathComponent("ExternalAudioTarget", isDirectory: true)
        try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
        let targetFile = targetFolder.appendingPathComponent("target-audio.caf")
        try writeFile(to: targetFile)

        try FileManager.default.removeItem(at: symlinkedLibrary.audioDirectory)
        let audioLink = symlinkedLibrary.root.appendingPathComponent("Audio", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: audioLink, withDestinationURL: targetFolder)

        let trashedInSymlinkedAudio = try saveMeeting(
            in: symlinkedLibrary,
            date: .distantPast,
            files: ["target-audio.caf"],
            deletedAt: Date(timeIntervalSince1970: 5_000)
        )
        try symlinkedLibrary.purgeTrashed(trashedInSymlinkedAudio.id)

        XCTAssertTrue(FileManager.default.fileExists(atPath: targetFile.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: symlinkedLibrary.meetingsDirectory.appendingPathComponent(trashedInSymlinkedAudio.id.uuidString + ".json").path
        ))
    }

    func testApplyGeneratedTitleAtomicWithRemoveAudio() throws {
        let library = try temporaryLibrary()

        func makeAutomaticMeeting(file: String?, text: String) throws -> Meeting {
            var meeting = Meeting(title: "", source: "Test")
            meeting.date = .distantPast
            meeting.title = meeting.defaultTitle
            meeting.automaticTitle = meeting.title
            meeting.status = .ready
            if let file {
                meeting.audioFiles = [file]
                meeting.audioOffsets = [file: 3]
                try writeFile(to: library.audioURL(file))
            }
            var segment = TranscriptSegment(start: 0, end: 5, speaker: "Я", text: text)
            segment.audioFile = file
            meeting.segments = [segment]
            try library.save(meeting)
            return meeting
        }

        // Ordering A: generated title is applied inside removeAudio's beforeCommit hook.
        let meetingA = try makeAutomaticMeeting(file: "track-a.caf", text: "Обсудили итоги релиза")
        let meetingAID = meetingA.id
        let removalA = try library.removeAudio(
            from: meetingA,
            names: ["track-a.caf"],
            beforeCommit: {
                _ = try! library.applyGeneratedTitle(
                    "Итоги релиза",
                    to: meetingAID,
                    expectedSegmentTexts: ["Обсудили итоги релиза"]
                )
            }
        )
        XCTAssertEqual(removalA.failedFiles, 0)
        let reloadedA = try library.read(meetingA.id)
        XCTAssertEqual(reloadedA.title, "Итоги релиза")
        XCTAssertEqual(reloadedA.titleOrigin, .generated)
        XCTAssertTrue(reloadedA.audioFiles.isEmpty)
        XCTAssertTrue(reloadedA.audioOffsets.isEmpty)

        // Ordering B: removeAudio completes first, then applyGeneratedTitle runs.
        let meetingB = try makeAutomaticMeeting(file: "track-b.caf", text: "Обсудили итоги релиза")
        let removalB = try library.removeAudio(from: meetingB, names: ["track-b.caf"])
        XCTAssertEqual(removalB.failedFiles, 0)
        let appliedB = try library.applyGeneratedTitle(
            "Итоги релиза",
            to: meetingB.id,
            expectedSegmentTexts: ["Обсудили итоги релиза"]
        )
        XCTAssertNotNil(appliedB)
        let reloadedB = try library.read(meetingB.id)
        XCTAssertEqual(reloadedB.title, "Итоги релиза")
        XCTAssertEqual(reloadedB.titleOrigin, .generated)
        XCTAssertTrue(reloadedB.audioFiles.isEmpty)
        XCTAssertTrue(reloadedB.audioOffsets.isEmpty)

        // Stale text guard: changed segment text prevents applying the title.
        var meetingC = try makeAutomaticMeeting(file: nil, text: "Черновая реплика")
        let initialTitleC = meetingC.title
        meetingC.segments[0].text = "Исправленная реплика"
        try library.save(meetingC)
        let staleResult = try library.applyGeneratedTitle(
            "Итоги релиза",
            to: meetingC.id,
            expectedSegmentTexts: ["Черновая реплика"]
        )
        XCTAssertNil(staleResult)
        let reloadedC = try library.read(meetingC.id)
        XCTAssertEqual(reloadedC.title, initialTitleC)
        XCTAssertNil(reloadedC.titleOrigin)
    }

    func testClearFolderAndUpdateMeetingIfPresentRespectPurgedAndAudioCleanedMeetings() throws {
        let library = try temporaryLibrary()
        let folderID = UUID()
        let otherFolderID = UUID()

        var purged = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["purged.caf"],
            deletedAt: Date(timeIntervalSince1970: 5_000)
        )
        purged.folderID = folderID
        try library.save(purged)
        try writeFile(to: library.audioURL("purged.caf"))
        try library.purgeTrashed(purged.id)

        let purgedJSON = library.meetingsDirectory.appendingPathComponent(purged.id.uuidString + ".json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: purgedJSON.path))
        XCTAssertNil(try library.updateMeetingIfPresent(purged.id) {
            $0.folderID = nil
            return true
        })
        XCTAssertTrue(try library.clearFolder(folderID, for: [purged.id]).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: purgedJSON.path))

        var cleaned = try saveMeeting(in: library, date: .distantPast, files: ["cleaned.caf"])
        cleaned.folderID = folderID
        try library.save(cleaned)
        try writeFile(to: library.audioURL("cleaned.caf"))

        var trashedInFolder = try saveMeeting(
            in: library,
            date: .distantPast,
            files: [],
            deletedAt: Date(timeIntervalSince1970: 6_000)
        )
        trashedInFolder.folderID = folderID
        try library.save(trashedInFolder)

        var untouched = try saveMeeting(in: library, date: .distantPast, files: ["untouched.caf"])
        untouched.folderID = otherFolderID
        try library.save(untouched)

        let removal = try library.removeAudio(from: cleaned, names: ["cleaned.caf"])
        XCTAssertEqual(removal.failedFiles, 0)
        XCTAssertTrue(removal.meeting.audioFiles.isEmpty)

        let cleared = try library.clearFolder(
            folderID,
            for: [purged.id, cleaned.id, trashedInFolder.id, untouched.id]
        )
        XCTAssertEqual(Set(cleared.map(\.id)), Set([cleaned.id, trashedInFolder.id]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: purgedJSON.path))

        let reloadedCleaned = try library.read(cleaned.id)
        XCTAssertNil(reloadedCleaned.folderID)
        XCTAssertTrue(reloadedCleaned.audioFiles.isEmpty)
        XCTAssertTrue(reloadedCleaned.audioOffsets.isEmpty)
        XCTAssertEqual(reloadedCleaned.segments, cleaned.segments)
        XCTAssertEqual(reloadedCleaned.title, cleaned.title)

        let reloadedTrashed = try library.read(trashedInFolder.id)
        XCTAssertNil(reloadedTrashed.folderID)
        XCTAssertEqual(reloadedTrashed.deletedAt, trashedInFolder.deletedAt)

        let reloadedUntouched = try library.read(untouched.id)
        XCTAssertEqual(reloadedUntouched.folderID, otherFolderID)
        XCTAssertEqual(reloadedUntouched.audioFiles, ["untouched.caf"])
    }

    func testUpdateSegmentSpeakersAndRollbackRespectPurgedAndAudioCleanedMeetings() throws {
        let library = try temporaryLibrary()

        let purged = try saveMeeting(
            in: library,
            date: .distantPast,
            files: ["purged-speaker.caf"],
            deletedAt: Date(timeIntervalSince1970: 5_000)
        )
        try writeFile(to: library.audioURL("purged-speaker.caf"))
        try library.purgeTrashed(purged.id)

        let purgedJSON = library.meetingsDirectory.appendingPathComponent(purged.id.uuidString + ".json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: purgedJSON.path))
        XCTAssertNil(try library.updateSegmentSpeakers(
            in: purged.id,
            speakerBySegmentID: [purged.segments[0].id: "Новое имя"]
        ))
        XCTAssertFalse(FileManager.default.fileExists(atPath: purgedJSON.path))

        var meeting = Meeting(title: "Разговор", source: "Test")
        meeting.date = .distantPast
        meeting.status = .ready
        meeting.folderID = UUID()
        meeting.audioFiles = ["track-mic.caf"]
        meeting.audioOffsets = ["track-mic.caf": 2]
        let seg1 = TranscriptSegment(start: 2, end: 5, speaker: "Анна", text: "Первая реплика")
        let seg2 = TranscriptSegment(start: 6, end: 9, speaker: "Борис", text: "Вторая реплика")
        meeting.segments = [seg1, seg2]
        try library.save(meeting)
        try writeFile(to: library.audioURL("track-mic.caf"))

        let removal = try library.removeAudio(from: meeting, names: ["track-mic.caf"])
        XCTAssertEqual(removal.failedFiles, 0)

        let update = try XCTUnwrap(try library.updateSegmentSpeakers(
            in: meeting.id,
            speakerBySegmentID: [seg1.id: "Мария"]
        ))
        XCTAssertEqual(update.previousSpeakers, [seg1.id: "Анна"])
        XCTAssertEqual(update.updated.segments.map(\.speaker), ["Мария", "Борис"])
        XCTAssertTrue(update.updated.audioFiles.isEmpty)
        XCTAssertTrue(update.updated.audioOffsets.isEmpty)

        let reloadedAfterUpdate = try library.read(meeting.id)
        XCTAssertEqual(reloadedAfterUpdate.segments.map(\.speaker), ["Мария", "Борис"])
        XCTAssertTrue(reloadedAfterUpdate.audioFiles.isEmpty)
        XCTAssertTrue(reloadedAfterUpdate.audioOffsets.isEmpty)
        XCTAssertEqual(reloadedAfterUpdate.folderID, meeting.folderID)
        XCTAssertEqual(reloadedAfterUpdate.title, meeting.title)

        let rollback = try XCTUnwrap(try library.updateSegmentSpeakers(
            in: meeting.id,
            speakerBySegmentID: update.previousSpeakers
        ))
        XCTAssertEqual(rollback.updated.segments.map(\.speaker), ["Анна", "Борис"])
        XCTAssertTrue(rollback.updated.audioFiles.isEmpty)
        XCTAssertTrue(rollback.updated.audioOffsets.isEmpty)

        let reloadedAfterRollback = try library.read(meeting.id)
        XCTAssertEqual(reloadedAfterRollback.segments.map(\.speaker), ["Анна", "Борис"])
        XCTAssertTrue(reloadedAfterRollback.audioFiles.isEmpty)
        XCTAssertTrue(reloadedAfterRollback.audioOffsets.isEmpty)

        var micMeeting = Meeting(title: "Микрофон", source: "Test")
        micMeeting.date = .distantPast
        micMeeting.status = .ready
        micMeeting.audioFiles = ["call-mic.caf", "call-remote.caf"]
        let micSeg = TranscriptSegment(start: 0, end: 3, speaker: "Я", text: "Моя реплика")
        micMeeting.segments = [micSeg]
        try library.save(micMeeting)

        let roleUpdate = try XCTUnwrap(try library.updateSegmentSpeakers(
            in: micMeeting.id,
            speakerBySegmentID: [micSeg.id: "Ведущий"],
            preserveMissingAudioTrackOnSpeakerRoleChange: true
        ))
        XCTAssertEqual(roleUpdate.previousSpeakers, [micSeg.id: "Я"])
        XCTAssertEqual(roleUpdate.updated.segments[0].speaker, "Ведущий")
        XCTAssertEqual(roleUpdate.updated.segments[0].audioFile, "call-mic.caf")
    }

    func testMeetingDecodingDeduplicatesIdenticalLegacyAndExplicitDuplicateSegmentIDs() throws {
        let legacyMeetingID = UUID()
        let legacyJSON = """
        {
            "id": "\(legacyMeetingID.uuidString)",
            "title": "Старая встреча",
            "date": 750000000,
            "source": "Толк",
            "duration": 10,
            "status": "ready",
            "segments": [
                {
                    "start": 1.5,
                    "end": 4.0,
                    "speaker": "Анна",
                    "text": "Повторяющаяся реплика"
                },
                {
                    "start": 1.5,
                    "end": 4.0,
                    "speaker": "Анна",
                    "text": "Повторяющаяся реплика"
                }
            ]
        }
        """
        let legacyData = Data(legacyJSON.utf8)
        let decoder = JSONDecoder()
        let decodedLegacy1 = try decoder.decode(Meeting.self, from: legacyData)
        let decodedLegacy2 = try decoder.decode(Meeting.self, from: legacyData)

        XCTAssertEqual(decodedLegacy1.segments.count, 2)
        XCTAssertNotEqual(decodedLegacy1.segments[0].id, decodedLegacy1.segments[1].id)
        XCTAssertEqual(
            decodedLegacy1.segments[0].id,
            TranscriptSegment.deterministicID(start: 1.5, end: 4.0, speaker: "Анна", text: "Повторяющаяся реплика")
        )
        XCTAssertEqual(decodedLegacy1.segments.map(\.id), decodedLegacy2.segments.map(\.id))

        let explicitMeetingID = UUID()
        let duplicateSegmentID = UUID()
        let explicitJSON = """
        {
            "id": "\(explicitMeetingID.uuidString)",
            "title": "Встреча с дубликатом ID",
            "date": 750000000,
            "source": "Zoom",
            "duration": 12,
            "status": "ready",
            "segments": [
                {
                    "id": "\(duplicateSegmentID.uuidString)",
                    "start": 1.5,
                    "end": 4.5,
                    "speaker": "Анна",
                    "text": "Первая реплика",
                    "audioFile": "track-mic.caf"
                },
                {
                    "id": "\(duplicateSegmentID.uuidString)",
                    "start": 6.0,
                    "end": 9.5,
                    "speaker": "Борис",
                    "text": "Вторая реплика",
                    "audioFile": "track-remote.caf"
                }
            ]
        }
        """
        let decodedExplicit = try decoder.decode(Meeting.self, from: Data(explicitJSON.utf8))
        XCTAssertEqual(decodedExplicit.segments.count, 2)
        XCTAssertEqual(decodedExplicit.segments[0].id, duplicateSegmentID)
        XCTAssertNotEqual(decodedExplicit.segments[0].id, decodedExplicit.segments[1].id)

        XCTAssertEqual(decodedExplicit.segments[0].start, 1.5)
        XCTAssertEqual(decodedExplicit.segments[0].end, 4.5)
        XCTAssertEqual(decodedExplicit.segments[0].speaker, "Анна")
        XCTAssertEqual(decodedExplicit.segments[0].text, "Первая реплика")
        XCTAssertEqual(decodedExplicit.segments[0].audioFile, "track-mic.caf")

        XCTAssertEqual(decodedExplicit.segments[1].start, 6.0)
        XCTAssertEqual(decodedExplicit.segments[1].end, 9.5)
        XCTAssertEqual(decodedExplicit.segments[1].speaker, "Борис")
        XCTAssertEqual(decodedExplicit.segments[1].text, "Вторая реплика")
        XCTAssertEqual(decodedExplicit.segments[1].audioFile, "track-remote.caf")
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
