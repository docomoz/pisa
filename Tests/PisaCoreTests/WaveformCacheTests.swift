import XCTest
@testable import PisaCore

final class WaveformCacheTests: XCTestCase {
    func testRoundTripAcrossLibraryReopenAndBackupExclusion() throws {
        let library = try temporaryLibrary()
        let id = UUID()
        let mic = try library.audioURL("\(id.uuidString)-mic.caf")
        let remote = try library.audioURL("\(id.uuidString)-remote.caf")
        try Data(repeating: 1, count: 4_096).write(to: mic)
        try Data(repeating: 2, count: 8_192).write(to: remote)

        let fingerprints = try XCTUnwrap([
            WaveformSourceFingerprint.make(url: mic, offset: 0),
            WaveformSourceFingerprint.make(url: remote, offset: 0.25),
        ].compactMap { $0 })
        XCTAssertEqual(fingerprints.count, 2)

        let peaks = (0..<CachedWaveform.binCount).map { Float($0) / Float(CachedWaveform.binCount - 1) }
        let waveform = CachedWaveform(duration: 3600.5, sources: fingerprints, peaks: peaks)
        try library.saveCachedWaveform(waveform, for: id)

        let cacheURL = library.waveformCacheURL(id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))
        let backupValues = try library.waveformsDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(backupValues.isExcludedFromBackup, true)

        let reopened = try MeetingLibrary(root: library.root)
        XCTAssertEqual(reopened.cachedWaveform(for: id, sources: fingerprints, duration: 3600.5), waveform)
        XCTAssertEqual(reopened.cachedWaveform(for: id, sources: fingerprints), waveform)
        XCTAssertEqual(reopened.cachedWaveform(for: id, sources: fingerprints, duration: 3600.53), waveform)
    }

    func testInvalidatesOnAudioFileChangeOffsetOrDurationDrift() throws {
        let library = try temporaryLibrary()
        let id = UUID()
        let audio = try library.audioURL("\(id.uuidString)-mic.caf")
        try Data(repeating: 3, count: 4_096).write(to: audio)

        let original = try XCTUnwrap(WaveformSourceFingerprint.make(url: audio, offset: 0))
        let peaks = Array(repeating: Float(0.5), count: CachedWaveform.binCount)
        try library.saveCachedWaveform(CachedWaveform(duration: 120, sources: [original], peaks: peaks), for: id)

        let shiftedOffset = try XCTUnwrap(WaveformSourceFingerprint.make(url: audio, offset: 0.5))
        XCTAssertNil(library.cachedWaveform(for: id, sources: [shiftedOffset], duration: 120))
        XCTAssertNil(library.cachedWaveform(for: id, sources: [original], duration: 121))

        // Atomic replacement changes inode and size, matching MeetingAudioArchive behavior.
        let replacement = library.audioDirectory.appendingPathComponent("staged.caf")
        try Data(repeating: 4, count: 2_048).write(to: replacement)
        _ = try FileManager.default.replaceItemAt(audio, withItemAt: replacement)

        let archived = try XCTUnwrap(WaveformSourceFingerprint.make(url: audio, offset: 0))
        XCTAssertNotEqual(original, archived)
        XCTAssertNil(library.cachedWaveform(for: id, sources: [archived], duration: 120))
    }

    func testRejectsInvalidCorruptedAndSymlinkCacheFiles() throws {
        let library = try temporaryLibrary()
        let id = UUID()
        let audio = try library.audioURL("\(id.uuidString)-mic.caf")
        try Data(repeating: 5, count: 1_024).write(to: audio)
        let fingerprint = try XCTUnwrap(WaveformSourceFingerprint.make(url: audio, offset: 0))

        // Invalid peak count or out-of-range values are never persisted.
        try library.saveCachedWaveform(CachedWaveform(duration: 10, sources: [fingerprint], peaks: [0.5]), for: id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.waveformCacheURL(id).path))
        var badPeaks = Array(repeating: Float(0.5), count: CachedWaveform.binCount)
        badPeaks[0] = 1.5
        try library.saveCachedWaveform(CachedWaveform(duration: 10, sources: [fingerprint], peaks: badPeaks), for: id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.waveformCacheURL(id).path))

        // Corrupted JSON and wrong schema version are ignored.
        try FileManager.default.createDirectory(at: library.waveformsDirectory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: library.waveformCacheURL(id))
        XCTAssertNil(library.cachedWaveform(for: id, sources: [fingerprint], duration: 10))

        let validPeaks = Array(repeating: Float(0.25), count: CachedWaveform.binCount)
        let wrongSchema = CachedWaveform(schemaVersion: 99, duration: 10, sources: [fingerprint], peaks: validPeaks)
        try JSONEncoder().encode(wrongSchema).write(to: library.waveformCacheURL(id))
        XCTAssertNil(library.cachedWaveform(for: id, sources: [fingerprint], duration: 10))

        // Symlinked cache entries are rejected.
        let external = library.root.appendingPathComponent("external.json")
        let valid = CachedWaveform(duration: 10, sources: [fingerprint], peaks: validPeaks)
        try JSONEncoder().encode(valid).write(to: external)
        try FileManager.default.removeItem(at: library.waveformCacheURL(id))
        try FileManager.default.createSymbolicLink(at: library.waveformCacheURL(id), withDestinationURL: external)
        XCTAssertNil(library.cachedWaveform(for: id, sources: [fingerprint], duration: 10))
    }

    func testCleanupOnRemoveAudioAndPurgeTrashed() throws {
        let library = try temporaryLibrary()
        var meeting = Meeting(title: "Встреча", source: "Test")
        let micName = "\(meeting.id.uuidString)-mic.caf"
        let cleanName = "\(meeting.id.uuidString)-mic.clean.caf"
        meeting.audioFiles = [micName, cleanName]
        try Data(repeating: 1, count: 2_048).write(to: library.audioURL(micName))
        try Data(repeating: 2, count: 2_048).write(to: library.audioURL(cleanName))
        try library.save(meeting)

        let fingerprint = try XCTUnwrap(WaveformSourceFingerprint.make(url: library.audioURL(micName), offset: 0))
        let waveform = CachedWaveform(duration: 60, sources: [fingerprint], peaks: Array(repeating: 0.4, count: CachedWaveform.binCount))
        try library.saveCachedWaveform(waveform, for: meeting.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.waveformCacheURL(meeting.id).path))

        // Removing only a .clean. track keeps the playback waveform cache intact.
        let afterCleanRemoval = try library.removeAudio(from: meeting, names: [cleanName])
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.waveformCacheURL(meeting.id).path))

        // Removing the original playback audio discards the cached waveform.
        _ = try library.removeAudio(from: afterCleanRemoval.meeting, names: [micName])
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.waveformCacheURL(meeting.id).path))

        // Purging a trashed meeting also removes its cached waveform.
        var trashed = Meeting(title: "Корзина", source: "Test")
        trashed.deletedAt = Date()
        try library.save(trashed)
        try library.saveCachedWaveform(waveform, for: trashed.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.waveformCacheURL(trashed.id).path))
        try library.purgeTrashed(trashed.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.waveformCacheURL(trashed.id).path))
    }

    private func temporaryLibrary() throws -> MeetingLibrary {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pisa-waveform-cache-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try MeetingLibrary(root: root)
    }
}
