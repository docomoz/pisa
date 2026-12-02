import Accelerate
import AVFoundation
import Foundation

enum AudioFileWaveform {
    struct LoadResult: Sendable {
        let peaks: [Float]
        let cached: CachedWaveform?
    }

    private struct ComputeKey: Hashable, Sendable {
        let libraryPath: String
        let meetingID: UUID
        let durationMilliseconds: Int64
        let fingerprints: [WaveformSourceFingerprint]
    }

    private actor ComputeCoordinator {
        private final class Entry {
            let task: Task<LoadResult, Never>
            var waiters: Set<UUID> = []

            init(task: Task<LoadResult, Never>) {
                self.task = task
            }
        }

        private var active: [ComputeKey: Entry] = [:]

        func run(
            key: ComputeKey,
            priority: TaskPriority,
            compute: @escaping @Sendable () -> LoadResult
        ) async -> LoadResult {
            let waiterID = UUID()
            let entry: Entry
            if let existing = active[key] {
                entry = existing
            } else {
                let task = Task.detached(priority: priority) {
                    compute()
                }
                let created = Entry(task: task)
                active[key] = created
                entry = created
            }
            entry.waiters.insert(waiterID)
            let task = entry.task
            let result = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                Task { await self.cancelWaiter(waiterID, for: key, entry: entry) }
            }
            finishWaiter(waiterID, for: key, entry: entry)
            return result
        }

        private func cancelWaiter(_ waiterID: UUID, for key: ComputeKey, entry: Entry) {
            guard active[key] === entry else { return }
            entry.waiters.remove(waiterID)
            if entry.waiters.isEmpty {
                active.removeValue(forKey: key)
                entry.task.cancel()
            }
        }

        private func finishWaiter(_ waiterID: UUID, for key: ComputeKey, entry: Entry) {
            guard active[key] === entry else { return }
            entry.waiters.remove(waiterID)
            if entry.waiters.isEmpty {
                active.removeValue(forKey: key)
            }
        }
    }

    private static let coordinator = ComputeCoordinator()

    static func cachedFingerprints(for sources: [RecordingAudioSource]) -> [WaveformSourceFingerprint]? {
        guard !sources.isEmpty else { return nil }
        var result: [WaveformSourceFingerprint] = []
        result.reserveCapacity(sources.count)
        for source in sources {
            guard let fingerprint = source.fingerprint else { return nil }
            result.append(fingerprint)
        }
        return result
    }

    static func resolveFingerprints(for sources: [RecordingAudioSource]) -> [WaveformSourceFingerprint]? {
        guard !sources.isEmpty else { return nil }
        var result: [WaveformSourceFingerprint] = []
        result.reserveCapacity(sources.count)
        for source in sources {
            guard let fingerprint = source.fingerprint ?? WaveformSourceFingerprint.make(url: source.url, offset: source.offset) else {
                return nil
            }
            result.append(fingerprint)
        }
        return result
    }

    static func loadCached(
        meetingID: UUID,
        sources: [RecordingAudioSource],
        duration: TimeInterval? = nil,
        in library: MeetingLibrary
    ) -> CachedWaveform? {
        guard let fingerprints = resolveFingerprints(for: sources) else { return nil }
        return library.cachedWaveform(for: meetingID, sources: fingerprints, duration: duration)
    }

    static func loadWithCache(
        meetingID: UUID,
        from sources: [RecordingAudioSource],
        duration: TimeInterval,
        in library: MeetingLibrary,
        priority: TaskPriority = .utility
    ) async -> LoadResult {
        guard !Task.isCancelled, !sources.isEmpty, duration.isFinite, duration > 0 else {
            return LoadResult(peaks: [], cached: nil)
        }
        let resolved = await Task.detached(priority: priority) { () -> ([WaveformSourceFingerprint]?, CachedWaveform?) in
            guard !Task.isCancelled else { return (nil, nil) }
            guard let fingerprints = resolveFingerprints(for: sources) else { return (nil, nil) }
            let cached = library.cachedWaveform(for: meetingID, sources: fingerprints, duration: duration)
            return (fingerprints, cached)
        }.value
        guard !Task.isCancelled else { return LoadResult(peaks: [], cached: nil) }
        if let cached = resolved.1 {
            return LoadResult(peaks: cached.peaks, cached: cached)
        }
        guard let fingerprints = resolved.0 else {
            let peaks = await load(from: sources, duration: duration)
            return LoadResult(peaks: peaks, cached: nil)
        }
        let key = ComputeKey(
            libraryPath: library.root.standardizedFileURL.path,
            meetingID: meetingID,
            durationMilliseconds: Int64((duration * 1000).rounded()),
            fingerprints: fingerprints
        )
        let result = await coordinator.run(key: key, priority: priority) {
            if let cached = library.cachedWaveform(for: meetingID, sources: fingerprints, duration: duration) {
                return LoadResult(peaks: cached.peaks, cached: cached)
            }
            let peaks = (try? readPeaks(from: sources, duration: duration)) ?? []
            guard !Task.isCancelled else { return LoadResult(peaks: [], cached: nil) }
            guard peaks.count == CachedWaveform.binCount else {
                return LoadResult(peaks: peaks, cached: nil)
            }
            let record = CachedWaveform(duration: duration, sources: fingerprints, peaks: peaks)
            guard record.isValid else { return LoadResult(peaks: peaks, cached: nil) }
            // Re-verify the source files on disk so a concurrent delete or archive cannot leave stale cache behind.
            let currentFingerprints = sources.compactMap { WaveformSourceFingerprint.make(url: $0.url, offset: $0.offset) }
            guard currentFingerprints == fingerprints else { return LoadResult(peaks: peaks, cached: nil) }
            try? library.saveCachedWaveform(record, for: meetingID)
            return LoadResult(peaks: peaks, cached: record)
        }
        return Task.isCancelled ? LoadResult(peaks: [], cached: nil) : result
    }

    static func load(from sources: [RecordingAudioSource], duration: TimeInterval) async -> [Float] {
        guard !Task.isCancelled, !sources.isEmpty, duration.isFinite, duration > 0 else { return [] }
        let worker = Task.detached(priority: .utility) {
            (try? readPeaks(from: sources, duration: duration)) ?? []
        }
        let peaks = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        return Task.isCancelled ? [] : peaks
    }

    private static func readPeaks(from sources: [RecordingAudioSource], duration: TimeInterval) throws -> [Float] {
        var peaks = Array(repeating: Float.zero, count: CachedWaveform.binCount)
        var readAudio = false
        for source in sources {
            try Task.checkCancellation()
            if (try? mergePeaks(from: source, duration: duration, into: &peaks)) == true {
                readAudio = true
            }
        }
        guard readAudio else { return [] }
        guard let maximum = peaks.max(), maximum > 0 else { return peaks }
        return peaks.map { $0 / maximum }
    }

    private static func mergePeaks(from source: RecordingAudioSource, duration: TimeInterval, into peaks: inout [Float]) throws -> Bool {
        try Task.checkCancellation()
        guard source.offset.isFinite, source.offset < duration else { return false }
        let file = try AVAudioFile(forReading: source.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frameCount = file.length
        let sampleRate = file.processingFormat.sampleRate
        guard frameCount > 0, sampleRate.isFinite, sampleRate > 0 else { return false }

        // Each track uses its own sample rate and starts at its playback offset.
        let binCount = peaks.count
        let boundaries = (0...binCount).map { bin -> AVAudioFramePosition in
            let time = duration * (Double(bin) / Double(binCount))
            let frame = ((time - source.offset) * sampleRate).rounded(.up)
            return frame >= Double(frameCount) ? frameCount : AVAudioFramePosition(max(0, frame))
        }
        var position = boundaries[0]
        let end = boundaries[binCount]
        let chunkSize: AVAudioFrameCount = 65_536
        guard position < end,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkSize),
              let channels = buffer.floatChannelData else { return false }
        let channelCount = Int(file.processingFormat.channelCount)
        var bin = 0
        if position > 0 { file.framePosition = position }
        var readAudio = false

        while position < end {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(chunkSize), end - position)))
            guard buffer.frameLength > 0 else { break }
            readAudio = true

            let chunkEnd = position + Int64(buffer.frameLength)
            var offset = 0
            while position < chunkEnd {
                while boundaries[bin + 1] <= position { bin += 1 }
                let rangeLength = min(chunkEnd, boundaries[bin + 1]) - position
                for channel in 0..<channelCount {
                    var peak: Float = 0
                    vDSP_maxmgv(channels[channel].advanced(by: offset), 1, &peak, vDSP_Length(rangeLength))
                    if peak.isFinite {
                        peaks[bin] = max(peaks[bin], peak)
                    }
                }
                position += rangeLength
                offset += Int(rangeLength)
            }
        }
        return readAudio
    }
}
