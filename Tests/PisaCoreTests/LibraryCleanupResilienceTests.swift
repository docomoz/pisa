import Foundation
import XCTest
@testable import PisaCore

final class LibraryCleanupResilienceTests: XCTestCase {
    func testRemoveAudioPreservesAudioAndLinkOnCorruptNeighborAndSucceedsAfterCleanup() throws {
        let library = try temporaryLibrary()
        var meeting = try saveMeeting(
            in: library,
            files: ["fixture.caf"],
            text: "Реплика встречи",
            interruptedBatchProgress: 0.4
        )
        let audioURL = try library.audioURL("fixture.caf")
        try Data(repeating: 7, count: 8_192).write(to: audioURL)
        let fingerprint = try XCTUnwrap(WaveformSourceFingerprint.make(url: audioURL, offset: 0))
        let waveform = CachedWaveform(
            duration: 10,
            sources: [fingerprint],
            peaks: Array(repeating: 0.3, count: CachedWaveform.binCount)
        )
        try library.saveCachedWaveform(waveform, for: meeting.id)
        try Data("checkpoint".utf8).write(to: library.batchTranscriptionURL(meeting.id))

        let corruptURL = library.meetingsDirectory.appendingPathComponent("corrupt.json")
        try Data("{broken".utf8).write(to: corruptURL)

        let blocked = try library.removeAudio(from: meeting, names: ["fixture.caf"])
        XCTAssertEqual(blocked.bytes, 0)
        XCTAssertEqual(blocked.failedFiles, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))
        XCTAssertEqual(blocked.meeting.audioFiles, ["fixture.caf"])
        XCTAssertEqual(blocked.meeting.audioOffsets, ["fixture.caf": 5])
        XCTAssertEqual(blocked.meeting.interruptedBatchProgress, 0.4)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.waveformCacheURL(meeting.id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.batchTranscriptionURL(meeting.id).path))

        let onDiskWhileBlocked = try library.read(meeting.id)
        XCTAssertEqual(onDiskWhileBlocked.audioFiles, ["fixture.caf"])
        XCTAssertEqual(onDiskWhileBlocked.audioOffsets, ["fixture.caf": 5])
        XCTAssertEqual(onDiskWhileBlocked.interruptedBatchProgress, 0.4)

        try FileManager.default.removeItem(at: corruptURL)
        meeting = onDiskWhileBlocked

        let succeeded = try library.removeAudio(from: meeting, names: ["fixture.caf"])
        XCTAssertGreaterThan(succeeded.bytes, 0)
        XCTAssertEqual(succeeded.failedFiles, 0)
        XCTAssertTrue(succeeded.meeting.audioFiles.isEmpty)
        XCTAssertTrue(succeeded.meeting.audioOffsets.isEmpty)
        XCTAssertNil(succeeded.meeting.interruptedBatchProgress)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audioURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.waveformCacheURL(meeting.id).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.batchTranscriptionURL(meeting.id).path))

        let onDiskAfterCleanup = try library.read(meeting.id)
        XCTAssertTrue(onDiskAfterCleanup.audioFiles.isEmpty)
        XCTAssertTrue(onDiskAfterCleanup.audioOffsets.isEmpty)
        XCTAssertNil(onDiskAfterCleanup.interruptedBatchProgress)
    }

    func testRemoveAudioDetachesConfirmedSharedAudioWithoutDeletingFromDisk() throws {
        let library = try temporaryLibrary()
        let first = try saveMeeting(in: library, files: ["shared.caf"])
        _ = try saveMeeting(in: library, files: ["shared.caf"])
        let sharedURL = try library.audioURL("shared.caf")
        try Data(repeating: 3, count: 4_096).write(to: sharedURL)

        let result = try library.removeAudio(from: first, names: ["shared.caf"])
        XCTAssertEqual(result.bytes, 0)
        XCTAssertEqual(result.failedFiles, 0)
        XCTAssertTrue(result.meeting.audioFiles.isEmpty)
        XCTAssertTrue(result.meeting.audioOffsets.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedURL.path))

        let reloaded = try library.read(first.id)
        XCTAssertTrue(reloaded.audioFiles.isEmpty)
        XCTAssertTrue(reloaded.audioOffsets.isEmpty)
    }

    func testRemoveAudioMixedConfirmedSharedAndUnverifiedUniqueWithCorruptNeighbor() throws {
        let library = try temporaryLibrary()
        let first = try saveMeeting(in: library, files: ["shared.caf", "unique.caf"])
        _ = try saveMeeting(in: library, files: ["shared.caf"])
        let sharedURL = try library.audioURL("shared.caf")
        let uniqueURL = try library.audioURL("unique.caf")
        try Data(repeating: 4, count: 4_096).write(to: sharedURL)
        try Data(repeating: 5, count: 4_096).write(to: uniqueURL)

        // Alphabetically sorts before UUIDs so snapshot must keep scanning to discover shared ownership.
        try Data("{broken".utf8).write(
            to: library.meetingsDirectory.appendingPathComponent("000-corrupt.json")
        )

        let result = try library.removeAudio(from: first, names: ["shared.caf", "unique.caf"])
        XCTAssertEqual(result.bytes, 0)
        XCTAssertEqual(result.failedFiles, 1)
        XCTAssertEqual(result.meeting.audioFiles, ["unique.caf"])
        XCTAssertEqual(result.meeting.audioOffsets, ["unique.caf": 5])
        XCTAssertTrue(FileManager.default.fileExists(atPath: sharedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: uniqueURL.path))

        let reloaded = try library.read(first.id)
        XCTAssertEqual(reloaded.audioFiles, ["unique.caf"])
        XCTAssertEqual(reloaded.audioOffsets, ["unique.caf": 5])
    }

    func testRemoveAudioPreservesConcurrentSegmentEditAcrossLibraryInstances() throws {
        let library = try temporaryLibrary()
        for index in 0..<250 {
            _ = try saveMeeting(in: library, files: ["neighbor-\(index).caf"], text: "Сосед \(index)")
        }
        let target = try saveMeeting(in: library, files: ["target.caf"], text: "original text")
        let targetURL = try library.audioURL("target.caf")
        try Data(repeating: 9, count: 8_192).write(to: targetURL)

        let secondaryLibrary = try MeetingLibrary(root: library.root)
        let targetID = target.id
        let result = try library.removeAudio(
            from: target,
            names: ["target.caf"],
            beforeCommit: {
                var edited = try! secondaryLibrary.read(targetID)
                edited.segments[0].text = "saved correction"
                edited.title = "Переименованная встреча"
                try! secondaryLibrary.save(edited)
            }
        )

        XCTAssertEqual(result.failedFiles, 0)
        XCTAssertGreaterThan(result.bytes, 0)
        XCTAssertTrue(result.meeting.audioFiles.isEmpty)
        XCTAssertTrue(result.meeting.audioOffsets.isEmpty)
        XCTAssertEqual(result.meeting.segments[0].text, "saved correction")
        XCTAssertEqual(result.meeting.title, "Переименованная встреча")

        let persisted = try library.read(target.id)
        XCTAssertTrue(persisted.audioFiles.isEmpty)
        XCTAssertTrue(persisted.audioOffsets.isEmpty)
        XCTAssertEqual(persisted.segments[0].text, "saved correction")
        XCTAssertEqual(persisted.title, "Переименованная встреча")
    }

    func testRemoveAudioPreservesConcurrentFolderClearAndSpeakerUpdateAcrossLibraryInstances() throws {
        let library = try temporaryLibrary()
        let folderID = UUID()
        var target = try saveMeeting(in: library, files: ["target-concurrent.caf"], text: "Реплика")
        target.folderID = folderID
        try library.save(target)
        let targetURL = try library.audioURL("target-concurrent.caf")
        try Data(repeating: 6, count: 8_192).write(to: targetURL)

        final class RollbackSpeakersBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: [UUID: String]?
            func set(_ next: [UUID: String]?) {
                lock.lock()
                value = next
                lock.unlock()
            }
            func get() -> [UUID: String]? {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let secondaryLibrary = try MeetingLibrary(root: library.root)
        let targetID = target.id
        let segmentID = target.segments[0].id
        let rollbackBox = RollbackSpeakersBox()

        let removal = try library.removeAudio(
            from: target,
            names: ["target-concurrent.caf"],
            beforeCommit: {
                _ = try! secondaryLibrary.clearFolder(folderID, for: [targetID])
                let speakerUpdate = try! secondaryLibrary.updateSegmentSpeakers(
                    in: targetID,
                    speakerBySegmentID: [segmentID: "Ведущий"]
                )
                rollbackBox.set(speakerUpdate?.previousSpeakers)
            }
        )

        XCTAssertEqual(removal.failedFiles, 0)
        XCTAssertGreaterThan(removal.bytes, 0)
        XCTAssertNil(removal.meeting.folderID)
        XCTAssertEqual(removal.meeting.segments[0].speaker, "Ведущий")
        XCTAssertTrue(removal.meeting.audioFiles.isEmpty)
        XCTAssertTrue(removal.meeting.audioOffsets.isEmpty)

        let persistedAfterRemoval = try library.read(target.id)
        XCTAssertNil(persistedAfterRemoval.folderID)
        XCTAssertEqual(persistedAfterRemoval.segments[0].speaker, "Ведущий")
        XCTAssertTrue(persistedAfterRemoval.audioFiles.isEmpty)
        XCTAssertTrue(persistedAfterRemoval.audioOffsets.isEmpty)

        let previousSpeakers = try XCTUnwrap(rollbackBox.get())
        XCTAssertEqual(previousSpeakers, [segmentID: "Я"])

        let rolledBack = try XCTUnwrap(try secondaryLibrary.updateSegmentSpeakers(
            in: target.id,
            speakerBySegmentID: previousSpeakers
        ))
        XCTAssertEqual(rolledBack.updated.segments[0].speaker, "Я")
        XCTAssertTrue(rolledBack.updated.audioFiles.isEmpty)
        XCTAssertTrue(rolledBack.updated.audioOffsets.isEmpty)
        XCTAssertNil(rolledBack.updated.folderID)

        let persistedAfterRollback = try library.read(target.id)
        XCTAssertEqual(persistedAfterRollback.segments[0].speaker, "Я")
        XCTAssertTrue(persistedAfterRollback.audioFiles.isEmpty)
        XCTAssertTrue(persistedAfterRollback.audioOffsets.isEmpty)
        XCTAssertNil(persistedAfterRollback.folderID)
    }

    func testMeetingLibrarySerializesConcurrentReadsAndSavesAcrossInstances() throws {
        let library = try temporaryLibrary()
        let meeting = try saveMeeting(in: library, files: ["track.caf"], text: "initial")
        let secondInstance = try MeetingLibrary(root: library.root)
        let queue = DispatchQueue(label: "test.library.concurrent", attributes: .concurrent)
        let group = DispatchGroup()
        let errorLock = NSLock()
        var errors: [Error] = []

        for iteration in 0..<40 {
            group.enter()
            queue.async {
                defer { group.leave() }
                do {
                    let reader = iteration.isMultiple(of: 2) ? library : secondInstance
                    var current = try reader.read(meeting.id)
                    current.notes = "note-\(iteration)"
                    try reader.save(current)
                } catch {
                    errorLock.lock()
                    errors.append(error)
                    errorLock.unlock()
                }
            }
        }
        group.wait()
        XCTAssertTrue(errors.isEmpty, "Concurrent read/save failed: \(errors)")
        let final = try library.read(meeting.id)
        XCTAssertEqual(final.audioFiles, ["track.caf"])
    }

    private func temporaryLibrary() throws -> MeetingLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pisa-cleanup-resilience-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try MeetingLibrary(root: root)
    }

    private func saveMeeting(
        in library: MeetingLibrary,
        files: [String],
        text: String = "Текст",
        interruptedBatchProgress: Double? = nil
    ) throws -> Meeting {
        var meeting = Meeting(title: "Встреча", source: "Test")
        meeting.status = .ready
        meeting.audioFiles = files
        meeting.audioOffsets = Dictionary(uniqueKeysWithValues: files.map { ($0, 5) })
        meeting.interruptedBatchProgress = interruptedBatchProgress
        var segment = TranscriptSegment(start: 5, end: 6, speaker: "Я", text: text)
        segment.audioFile = files.first
        meeting.segments = [segment]
        try library.save(meeting)
        return meeting
    }
}
