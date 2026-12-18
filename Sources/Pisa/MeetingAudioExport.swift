import AVFoundation
import Foundation

struct RecordingAudioSource: Hashable, Sendable {
    let url: URL
    let offset: TimeInterval
    // The URL stays stable when the archive installs a new file at the same path.
    var fileNumber: UInt64? = nil
    var fingerprint: WaveformSourceFingerprint? = nil
}

struct MeetingAudioStatus: Equatable, Sendable {
    struct Key: Equatable, Sendable {
        let audioFiles: [String]
        let audioOffsets: [String: Double]
        let audioArchive: MeetingAudioArchiveState?
        let globalGeneration: UInt64
        let meetingGeneration: UInt64
    }

    let key: Key
    let hasAudio: Bool
    let hasExportableAudio: Bool
    let playbackSources: [RecordingAudioSource]
}

enum MeetingAudioExport {
    static func sources(for meeting: Meeting, in library: MeetingLibrary) throws -> [URL] {
        // Echo cancellation can store an additional copy of the microphone track.
        try meeting.audioFiles.filter { !$0.contains(".clean.") }
            .map { try library.audioURL($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func hasAudio(for meeting: Meeting, in library: MeetingLibrary) -> Bool {
        let files = FileManager.default
        return meeting.audioFiles.contains { name in
            guard let url = try? library.audioURL(name),
                  files.fileExists(atPath: url.path),
                  let file = try? AVAudioFile(forReading: url) else { return false }
            return file.length > 0
        }
    }

    static func audioStatus(for meeting: Meeting, in library: MeetingLibrary, key: MeetingAudioStatus.Key) -> MeetingAudioStatus {
        guard !meeting.audioFiles.isEmpty else {
            return MeetingAudioStatus(key: key, hasAudio: false, hasExportableAudio: false, playbackSources: [])
        }
        let files = FileManager.default
        let directory = library.audioDirectory.resolvingSymlinksInPath()
        var hasAudio = false
        var hasExportableAudio = false
        var hasExportPathError = false
        var playbackSources: [RecordingAudioSource] = []

        struct FileProbe {
            let url: URL?
            let exists: Bool
            let isRegularInDirectory: Bool
            let fileNumber: UInt64?
            let hasFrames: Bool?
        }
        var probes: [String: FileProbe] = [:]

        for name in meeting.audioFiles {
            let isClean = name.contains(".clean.")
            let probe: FileProbe
            if let existing = probes[name] {
                probe = existing
            } else if let url = try? library.audioURL(name) {
                let attributes = try? files.attributesOfItem(atPath: url.path)
                let isRegular = attributes?[.type] as? FileAttributeType == .typeRegular
                let exists = isRegular || files.fileExists(atPath: url.path)
                let inDirectory = isRegular && url.resolvingSymlinksInPath().deletingLastPathComponent() == directory
                let fileNumber = inDirectory ? (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value : nil
                let hasFrames: Bool? = (!hasAudio && exists)
                    ? ((try? AVAudioFile(forReading: url))?.length ?? 0) > 0
                    : nil
                probe = FileProbe(
                    url: url,
                    exists: exists,
                    isRegularInDirectory: inDirectory,
                    fileNumber: fileNumber,
                    hasFrames: hasFrames
                )
                probes[name] = probe
            } else {
                probe = FileProbe(url: nil, exists: false, isRegularInDirectory: false, fileNumber: nil, hasFrames: nil)
                probes[name] = probe
            }

            if !hasAudio {
                if let known = probe.hasFrames {
                    if known { hasAudio = true }
                } else if probe.exists, let url = probe.url,
                          let file = try? AVAudioFile(forReading: url), file.length > 0 {
                    hasAudio = true
                }
            }

            if !isClean {
                if probe.url == nil {
                    hasExportPathError = true
                } else if probe.exists {
                    hasExportableAudio = true
                }
                let offset = meeting.audioOffsets[name] ?? 0
                if offset.isFinite, let url = probe.url, probe.isRegularInDirectory {
                    let fingerprint = WaveformSourceFingerprint.make(url: url, offset: offset)
                    playbackSources.append(RecordingAudioSource(
                        url: url,
                        offset: offset,
                        fileNumber: probe.fileNumber,
                        fingerprint: fingerprint
                    ))
                }
            }
        }

        if hasExportPathError {
            hasExportableAudio = false
        }
        return MeetingAudioStatus(
            key: key,
            hasAudio: hasAudio,
            hasExportableAudio: hasExportableAudio,
            playbackSources: playbackSources
        )
    }

    static func playbackSources(for meeting: Meeting, in library: MeetingLibrary) -> [RecordingAudioSource] {
        let directory = library.audioDirectory.resolvingSymlinksInPath()
        return meeting.audioFiles.filter { !$0.contains(".clean.") }.compactMap { name in
            let offset = meeting.audioOffsets[name] ?? 0
            guard offset.isFinite, let url = try? library.audioURL(name),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  url.resolvingSymlinksInPath().deletingLastPathComponent() == directory else { return nil }
            let fingerprint = WaveformSourceFingerprint.make(url: url, offset: offset)
            return RecordingAudioSource(
                url: url,
                offset: offset,
                fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
                fingerprint: fingerprint
            )
        }
    }

    static func preparePlayback(_ sources: [RecordingAudioSource]) async
        -> (asset: AVAsset, duration: TimeInterval, sources: [RecordingAudioSource])? {
        let composition = AVMutableComposition()
        var available: [RecordingAudioSource] = []
        for source in sources {
            guard !Task.isCancelled else { return nil }
            do {
                try await insert(source, into: composition, clipBeforeStart: true)
                available.append(source)
            } catch {
                if Task.isCancelled { return nil }
            }
        }
        let duration = composition.duration.seconds
        guard !Task.isCancelled, !available.isEmpty, duration.isFinite, duration > 0 else { return nil }
        return (composition, duration, available)
    }

    private static func insert(_ source: RecordingAudioSource, into composition: AVMutableComposition,
                               clipBeforeStart: Bool = false) async throws {
        let asset = AVURLAsset(url: source.url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw PisaError.message(L("Не удалось прочитать дорожку записи"))
        }
        var range = try await track.load(.timeRange)
        var start = CMTime(seconds: source.offset, preferredTimescale: 48_000)
        if clipBeforeStart {
            try Task.checkCancellation()
            guard start.isNumeric, range.start.isNumeric, range.duration.isNumeric,
                  range.duration > .zero, range.duration + min(start, .zero) > .zero else {
                throw PisaError.message(L("Аудиодорожка встречи пуста"))
            }
            if start < .zero {
                range = CMTimeRange(start: range.start - start, duration: range.duration + start)
                start = .zero
            }
        }
        guard let target = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw PisaError.message(L("Не удалось прочитать дорожку записи"))
        }
        do {
            try target.insertTimeRange(range, of: track, at: start)
        } catch {
            composition.removeTrack(target)
            throw error
        }
    }

    static func write(_ meeting: Meeting, from library: MeetingLibrary, to destination: URL) async throws {
        let sources = try sources(for: meeting, in: library)
        guard !sources.isEmpty else { throw PisaError.message(L("Аудио этой встречи недоступно")) }
        let destinationPath = destination.resolvingSymlinksInPath()
        guard !sources.contains(where: { $0.resolvingSymlinksInPath() == destinationPath }) else {
            throw PisaError.message(L("Выберите другое имя для экспортируемого файла"))
        }

        let composition = AVMutableComposition()
        var insertedCount = 0
        var lastInsertError: Error?
        for source in sources {
            try Task.checkCancellation()
            let offset = meeting.audioOffsets[source.lastPathComponent] ?? 0
            do {
                try await insert(
                    RecordingAudioSource(url: source, offset: offset),
                    into: composition,
                    clipBeforeStart: true
                )
                insertedCount += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                lastInsertError = error
            }
        }
        let compositionDuration = composition.duration.seconds
        guard insertedCount > 0, compositionDuration.isFinite, compositionDuration > 0 else {
            throw lastInsertError ?? PisaError.message(L("Аудио этой встречи недоступно"))
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw PisaError.message(L("Не удалось подготовить экспорт аудио"))
        }

        let files = FileManager.default
        let replacesExistingFile = files.fileExists(atPath: destination.path)
        let staging = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: staging) }
        let output = staging.appendingPathComponent("Audio.m4a")
        try await exporter.export(to: output, as: .m4a)
        if replacesExistingFile {
            _ = try files.replaceItemAt(destination, withItemAt: output)
        } else {
            try files.moveItem(at: output, to: destination)
        }
    }
}
