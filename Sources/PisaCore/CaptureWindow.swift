import Foundation
import AVFoundation

/// Metadata captured atomically on AudioCapture's writer queue. `frames` is an
/// upper bound published only after writes succeed, not a CAF header estimate.
public struct CaptureTrackBoundary: Sendable {
    public let url: URL
    public let offset: Double
    public let frames: Int64
    public let sampleRate: Double

    public init(url: URL, offset: Double, frames: Int64, sampleRate: Double) {
        self.url = url
        self.offset = offset
        self.frames = frames
        self.sampleRate = sampleRate
    }
}

public struct CaptureWindowFile: Sendable {
    public let url: URL
    public let original: URL
    public let offset: Double

    public init(url: URL, original: URL, offset: Double) {
        self.url = url
        self.original = original
        self.offset = offset
    }
}

public enum CaptureWindow {
    public static func live(_ tracks: [CaptureTrackBoundary], start: Double, end: Double, directory: URL) throws
        -> (files: [CaptureWindowFile], echoHistory: [CaptureWindowFile]) {
        let current = try copy(tracks, start: start, end: end, directory: directory, startRounding: .up)
        guard start > 0, current.contains(where: { $0.url.lastPathComponent.contains("-mic.") }),
              current.contains(where: { $0.url.lastPathComponent.contains("-remote.") }) else { return (current, []) }
        // Keep the recognizer's two inputs bounded by the committed cursor.
        // Only the acoustic canceller sees these longer, still bounded snapshots.
        let history = try copy(tracks, start: max(0, start - 30), end: end, directory: directory)
        return (current, history)
    }

    /// Copies only the already-written prefix. Called off the capture queue;
    /// an incomplete or unreadable snapshot fails without advancing the cursor.
    public static func copy(_ tracks: [CaptureTrackBoundary], start: Double, end: Double, directory: URL,
                            startRounding: FloatingPointRoundingRule = .down) throws -> [CaptureWindowFile] {
        guard start.isFinite, end.isFinite, start >= 0, end > start else { throw PisaError.message(PisaL10n.tr("Некорректный диапазон аудио")) }
        var outputs: [CaptureWindowFile] = []
        do {
            for track in tracks {
                guard track.offset.isFinite, track.offset >= 0, track.sampleRate.isFinite, track.sampleRate > 0, track.frames >= 0 else { throw PisaError.message(PisaL10n.tr("Некорректная граница аудио")) }
                let lower = min(track.frames, max(0, Int64(((start - track.offset) * track.sampleRate).rounded(startRounding))))
                let upper = min(track.frames, max(0, Int64(ceil((end - track.offset) * track.sampleRate))))
                guard upper > lower else { continue }
                let reader = try AVAudioFile(forReading: track.url)
                guard reader.processingFormat.sampleRate == track.sampleRate, reader.length >= upper else { throw PisaError.message(PisaL10n.tr("Аудио ещё не готово для чтения")) }
                reader.framePosition = lower
                let originalName = track.url.lastPathComponent
                let suffix = originalName.contains("-mic.") ? "-mic.caf" : "-remote.caf"
                let destination = directory.appendingPathComponent(UUID().uuidString + suffix)
                let format = reader.processingFormat
                outputs.append(CaptureWindowFile(url: destination, original: track.url, offset: track.offset + Double(lower) / track.sampleRate))
                let writer = try AVAudioFile(forWriting: destination, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
                defer { writer.close() }
                var remaining = upper - lower
                while remaining > 0 {
                    let count = AVAudioFrameCount(min(remaining, 4096))
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw PisaError.message(PisaL10n.tr("Не удалось подготовить аудио")) }
                    try reader.read(into: buffer, frameCount: count)
                    guard buffer.frameLength > 0 else { throw PisaError.message(PisaL10n.tr("Аудио ещё не готово для чтения")) }
                    try writer.write(from: buffer)
                    remaining -= Int64(buffer.frameLength)
                }
            }
            return outputs
        } catch {
            for output in outputs { try? FileManager.default.removeItem(at: output.url) }
            throw error
        }
    }
}
