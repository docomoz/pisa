import Foundation
import AVFoundation

/// Lightweight VAD keeps residual noise/silence away from a generative recognizer.
/// One CPU thread; no speaker embeddings or diarization of the microphone track.
final class SpeechDetector {
    private let detector: OpaquePointer
    private let leadingContext = 4096
    init() throws {
        guard let model = Bundle.main.url(forResource: "silero_vad", withExtension: "onnx") else { throw PisaError.message(L("В приложении отсутствует модель определения речи")) }
        var instance: OpaquePointer?
        model.path.withCString { path in "cpu".withCString { provider in
            var config = SherpaOnnxVadModelConfig()
            config.silero_vad.model = path
            config.silero_vad.threshold = 0.5
            config.silero_vad.min_silence_duration = 0.5
            config.silero_vad.min_speech_duration = 0.1
            config.silero_vad.window_size = 512
            // Recognition chooses its own quiet boundaries inside this bounded
            // region. A VAD-forced 24 s cut used to bisect words before ASR saw them.
            config.silero_vad.max_speech_duration = 60
            config.sample_rate = 16000; config.num_threads = 1; config.provider = provider
            instance = SherpaOnnxCreateVoiceActivityDetector(&config, 90)
        } }
        guard let instance else { throw PisaError.message(L("Не удалось загрузить модель определения речи")) }
        detector = instance
    }
    deinit { SherpaOnnxDestroyVoiceActivityDetector(detector) }
    /// Run one continuous VAD stream across the entire file, so input chunk boundaries
    /// cannot split a short answer into two rejected fragments. Only time ranges remain.
    func regions(in url: URL) throws -> [VoiceRegion] {
        let reader = try PreparedTrackReader(url: url)
        return try regions(in: reader)
    }

    func regions(in reader: PreparedTrackReader, onProgress: ((Double) -> Void)? = nil) throws -> [VoiceRegion] {
        let duration = reader.duration
        startStream()
        var result: [VoiceRegion] = []
        try reader.withUnsafeSamples { buffer in
            guard let base = buffer.baseAddress else { return }
            let total = buffer.count
            var start = 0
            while start < total {
                if start % 65_536 == 0 { try Task.checkCancellation() }
                let count = min(512, total - start)
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(detector, base.advanced(by: start), Int32(count))
                result += drain(duration: duration)
                start += count
                if let onProgress, total > 0, start % 131_072 == 0 || start >= total {
                    onProgress(min(1, Double(start) / Double(total)))
                }
            }
        }
        finishStream()
        result += drain(duration: duration)
        // Forced long-speech splits may overlap only because of padding. Divide the
        // shared padding once, preserving coverage without transcribing it twice.
        if result.count > 1 {
            for i in 1..<result.count where result[i - 1].end > result[i].start {
                let boundary = (result[i - 1].end + result[i].start) / 2
                result[i - 1].end = boundary; result[i].start = boundary
            }
        }
        return result
    }
    private func drain(duration: Double) -> [VoiceRegion] {
        var result: [VoiceRegion] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(detector) == 0 {
            guard let segment = SherpaOnnxVoiceActivityDetectorFront(detector) else { break }
            let start = max(0, Double(segment.pointee.start - Int64(leadingContext)) / 16000 - 0.15)
            let end = min(duration, Double(segment.pointee.start + Int64(segment.pointee.n) - Int64(leadingContext)) / 16000 + 0.15)
            if end > start { result.append(VoiceRegion(start: start, end: end, embedding: nil)) }
            SherpaOnnxDestroySpeechSegment(segment); SherpaOnnxVoiceActivityDetectorPop(detector)
        }
        return result
    }
    func regions(_ samples: [Float]) -> [VoiceRegion] {
        startStream()
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for start in stride(from: 0, to: buffer.count, by: 512) {
                let count = min(512, buffer.count - start)
                SherpaOnnxVoiceActivityDetectorAcceptWaveform(detector, base.advanced(by: start), Int32(count))
            }
        }
        finishStream()
        var regions: [VoiceRegion] = []
        while SherpaOnnxVoiceActivityDetectorEmpty(detector) == 0 {
            guard let segment = SherpaOnnxVoiceActivityDetectorFront(detector) else { break }
            let start = max(0, Double(segment.pointee.start - Int64(leadingContext)) / 16000 - 0.15)
            let end = min(Double(samples.count) / 16000, Double(segment.pointee.start + Int64(segment.pointee.n) - Int64(leadingContext)) / 16000 + 0.15)
            if end > start {
                if let previous = regions.last, previous.end >= start {
                    regions[regions.count - 1].end = end
                } else { regions.append(VoiceRegion(start: start, end: end, embedding: nil)) }
            }
            SherpaOnnxDestroySpeechSegment(segment)
            SherpaOnnxVoiceActivityDetectorPop(detector)
        }
        return regions
    }
    private func startStream() {
        SherpaOnnxVoiceActivityDetectorReset(detector)
        // Recurrent VAD needs quiet context before a short first utterance. This
        // virtual padding never enters the audio file or transcript timeline.
        let silence = [Float](repeating: 0, count: 512)
        for _ in 0..<(leadingContext / 512) { SherpaOnnxVoiceActivityDetectorAcceptWaveform(detector, silence, 512) }
    }
    private func finishStream() {
        let silence = [Float](repeating: 0, count: 512)
        for _ in 0..<16 { SherpaOnnxVoiceActivityDetectorAcceptWaveform(detector, silence, 512) }
        SherpaOnnxVoiceActivityDetectorFlush(detector)
    }
}
