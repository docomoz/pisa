import Foundation

struct VoiceRegion: Sendable {
    var start: Double
    var end: Double
    var embedding: [Float]?
    var embeddingDuration: Double? = nil
    var speakerEvidenceIsMixed: Bool? = nil
    var recoveredSpeech = false
    // Recognition context may cross an acoustic cut, never the original VAD gap.
    var recoveryRange: Range<Int>? = nil
    var embeddingExclusions: [Range<Int>] = []
    // Keep integer bounds independently of displayed/recognition timestamps.
    var embeddingRange: Range<Int>? = nil
}
final class SpeakerEngine {
    /// Adaptive CPU thread count for standalone embedding extraction on Apple Silicon.
    /// Empirically ~37% faster than 2 threads on M3 for TitaNet embeddings.
    static var batchThreadCount: Int32 {
        Int32(min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)))
    }

    static func batchThreadCount(for mode: TranscriptionPerformance.Mode,
                                 isConstrainedMemory: Bool = SystemMemoryPolicy.current.isConstrained) -> Int32 {
        Int32(mode.batchEmbeddingThreadCount(activeProcessors: ProcessInfo.processInfo.activeProcessorCount,
                                             isConstrainedMemory: isConstrainedMemory))
    }

    /// Parallel CPU worker pool for independent remote diarization windows.
    /// 2 workers x 2 threads = 4 threads matches Apple Silicon P-cores and keeps
    /// macOS xzone Malloc Large high-water mark low (~450 MB instead of ~1.1 GB).
    static func batchDiarizationWorkerCount(for mode: TranscriptionPerformance.Mode) -> Int {
        switch mode {
        case .turbo:
            return min(2, max(1, ProcessInfo.processInfo.activeProcessorCount / 4))
        case .normal:
            return 2
        case .quiet:
            return 1
        }
    }

    /// Parallel CPU worker pool for standalone TitaNet embeddings in batch Phase A.
    static func batchEmbeddingWorkerCount(for mode: TranscriptionPerformance.Mode,
                                          isConstrainedMemory: Bool = SystemMemoryPolicy.current.isConstrained) -> Int {
        mode.batchEmbeddingWorkerCount(activeProcessors: ProcessInfo.processInfo.activeProcessorCount,
                                       isConstrainedMemory: isConstrainedMemory)
    }

    private var diarizer: OpaquePointer?
    private var fastSegmenter: PyannoteSegmenter?
    private let segmentationPath: String
    private let embeddingModelURL: URL
    private let embeddingThreadCount: Int32
    private var loadedExtractor: SpeakerEmbeddingExtractor?

    init(directory: URL, numThreads: Int32 = 2, embeddingThreads: Int32? = nil, provider: String = "cpu", preloadExtractor: Bool = false, preferDirectSegmentation: Bool = false) throws {
        let segmentation = directory.appendingPathComponent("segmentation.onnx").path
        let embedding = directory.appendingPathComponent("titanet.onnx")
        guard FileManager.default.fileExists(atPath: segmentation),
              FileManager.default.fileExists(atPath: embedding.path) else {
            throw PisaError.message(L("Не найдены модели разметки голосов"))
        }
        self.segmentationPath = segmentation
        self.embeddingModelURL = embedding
        let diarizerThreads = max(1, numThreads)
        self.embeddingThreadCount = max(1, embeddingThreads ?? diarizerThreads)
        if preloadExtractor {
            loadedExtractor = try SpeakerEmbeddingExtractor(model: embedding, numThreads: self.embeddingThreadCount)
        }
        if preferDirectSegmentation,
           let direct = PyannoteSegmenter(modelURL: URL(fileURLWithPath: segmentation), numThreads: diarizerThreads) {
            fastSegmenter = direct
            diarizer = nil
        } else {
            // Fall back seamlessly to Sherpa's diarizer (CPU or CoreML) when direct ORT
            // segmentation is not requested (e.g. saved-voice conflict checks) or unavailable.
            diarizer = Self.createDiarizer(segmentation: segmentation, embedding: embedding.path, provider: provider, threads: diarizerThreads)
                ?? (provider == "cpu" ? nil : Self.createDiarizer(segmentation: segmentation, embedding: embedding.path, provider: "cpu", threads: diarizerThreads))
            guard diarizer != nil else { throw PisaError.message(L("Не удалось загрузить модели голосов")) }
        }
    }

    private static func createDiarizer(segmentation: String, embedding: String, provider: String, threads: Int32) -> OpaquePointer? {
        segmentation.withCString { segmentation in
            embedding.withCString { embedding in
                provider.withCString { provider in
                    var config = SherpaOnnxOfflineSpeakerDiarizationConfig()
                    config.segmentation.pyannote.model = segmentation
                    config.segmentation.pyannote.window_shift_ratio = 0.25
                    config.segmentation.num_threads = threads
                    config.segmentation.provider = provider
                    config.embedding.model = embedding
                    config.embedding.num_threads = threads
                    config.embedding.provider = provider
                    config.clustering.num_clusters = -1
                    config.clustering.threshold = 0.65
                    config.min_duration_on = 0.5
                    config.min_duration_off = 0.3
                    return SherpaOnnxCreateOfflineSpeakerDiarization(&config)
                }
            }
        }
    }

    deinit { releaseDiarizer() }

    /// Free pyannote + Sherpa's internal TitaNet instance before extracting standalone
    /// embeddings or loading large ASR weights so two copies of titanet.onnx never coexist.
    func releaseDiarizer() {
        if let diarizer {
            SherpaOnnxDestroyOfflineSpeakerDiarization(diarizer)
            self.diarizer = nil
        }
        fastSegmenter = nil
    }

    private func extractor() -> SpeakerEmbeddingExtractor? {
        if let loadedExtractor { return loadedExtractor }
        let created = try? SpeakerEmbeddingExtractor(model: embeddingModelURL, numThreads: embeddingThreadCount)
        loadedExtractor = created
        return created
    }

    func regions(_ samples: [Float], extractEmbeddings: Bool = true) -> [VoiceRegion] {
        if let fastSegmenter, let raw = fastSegmenter.regions(in: samples) {
            guard extractEmbeddings else { return raw }
            let sampleRate = SpeakerEmbeddingExtractor.sampleRate
            return raw.map { region in
                var updated = region
                if let embRange = region.embeddingRange {
                    let evidence = self.embedding(samples, in: embRange, excluding: region.embeddingExclusions)
                    updated.embedding = evidence?.vector
                    updated.embeddingDuration = evidence?.duration
                    updated.speakerEvidenceIsMixed = SpeakerEmbeddingInput(range: embRange, exclusions: region.embeddingExclusions)
                        .hasSustainedOverlap(sampleCount: samples.count, sampleRate: sampleRate)
                }
                return updated
            }
        }
        guard let diarizer else { return [] }
        return Self.diarizeWindow(samples, using: diarizer, extractor: extractEmbeddings ? { self.embedding($0, in: $1, excluding: $2) } : nil)
    }

    private static func diarizeWindow(_ samples: [Float], using diarizer: OpaquePointer,
                                      extractor: (([Float], Range<Int>, [Range<Int>]) -> (vector: [Float], duration: Double)?)?) -> [VoiceRegion] {
        let sampleRate = SpeakerEmbeddingExtractor.sampleRate
        guard samples.count >= sampleRate,
              let result = SherpaOnnxOfflineSpeakerDiarizationProcess(diarizer, samples, Int32(samples.count)) else { return [] }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result) }
        let count = Int(SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result))
        guard count > 0, let sorted = SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result) else { return [] }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroySegment(sorted) }
        let turns: [SpeakerTurnPartition.Turn] = (0..<count).compactMap { index in
            let segment = sorted[index]
            let lower = max(0, Int(segment.start * Float(sampleRate)))
            let upper = min(samples.count, Int(segment.end * Float(sampleRate)))
            guard upper > lower else { return nil }
            return SpeakerTurnPartition.Turn(range: lower..<upper, speaker: Int(segment.speaker))
        }
        let regions = SpeakerTurnPartition.partition(turns, sampleCount: samples.count, sampleRate: sampleRate)
        return regions.compactMap { region in
            // Preserve even a short edge carved from a sustained overlap: losing
            // it here would let VAD recover it again with no conflict evidence.
            guard region.partitioned || region.range.count >= sampleRate / 2 else { return nil }
            // Local IDs are only used to locate overlap. Each clean interval has
            // its own acoustic evidence; no pooled audio can mix separate voices.
            let evidence = extractor?(samples, region.range, region.exclusions)
            let mixed: Bool? = extractor != nil || region.partitioned
                ? SpeakerEmbeddingInput(range: region.range, exclusions: region.exclusions)
                    .hasSustainedOverlap(sampleCount: samples.count, sampleRate: sampleRate) : nil
            return VoiceRegion(start: Double(region.range.lowerBound) / Double(sampleRate),
                end: Double(region.range.upperBound) / Double(sampleRate),
                embedding: evidence?.vector, embeddingDuration: evidence?.duration,
                speakerEvidenceIsMixed: mixed,
                embeddingExclusions: region.exclusions, embeddingRange: region.range)
        }
    }

    /// Recover voices from VAD speech missed by segmentation. Independent
    /// acoustic probes determine boundaries; text and saved names are not used.
    func recoveredRegions(_ samples: [Float], in range: Range<Int>) -> [VoiceRegion] {
        let sampleRate = SpeakerEmbeddingExtractor.sampleRate
        return SpeakerRecovery.recover(in: samples, range: range, sampleRate: sampleRate) { excerpt in
            self.vector(Array(samples[excerpt]))
        }.map { evidence in
            VoiceRegion(start: Double(evidence.range.lowerBound) / Double(sampleRate),
                end: Double(evidence.range.upperBound) / Double(sampleRate),
                embedding: evidence.vector,
                embeddingDuration: evidence.vector == nil ? nil : Double(evidence.range.count) / Double(sampleRate),
                recoveredSpeech: true, recoveryRange: range)
        }
    }

    /// Missing segmentation is not evidence of multiple voices. Only positive,
    /// sustained competing activity excludes an otherwise extractable sample.
    func hasConflictingSpeakerActivity(_ samples: [Float]) -> Bool {
        guard let diarizer, samples.count >= 16000,
              let result = SherpaOnnxOfflineSpeakerDiarizationProcess(diarizer, samples, Int32(samples.count)) else { return false }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result) }
        let count = Int(SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result))
        guard count > 0, let sorted = SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result) else { return false }
        defer { SherpaOnnxOfflineSpeakerDiarizationDestroySegment(sorted) }
        let duration = Double(samples.count) / 16000
        let activity = (0..<count).map { index in
            (speaker: Int(sorted[index].speaker), start: max(0, Double(sorted[index].start)), end: min(duration, Double(sorted[index].end)))
        }
        return SpeakerSampleQuality.hasSustainedConflict(activity)
    }

    func vector(_ samples: [Float], in range: Range<Int>, excluding overlaps: [Range<Int>]) -> [Float]? {
        embedding(samples, in: range, excluding: overlaps)?.vector
    }

    func embedding(_ samples: [Float], in range: Range<Int>, excluding overlaps: [Range<Int>]) -> (vector: [Float], duration: Double)? {
        let sampleRate = SpeakerEmbeddingExtractor.sampleRate
        let input = SpeakerEmbeddingInput(range: range, exclusions: overlaps)
        guard let excerpt = input.cleanRange(sampleCount: samples.count,
            minimumSamples: SpeakerEmbeddingExtractor.minimumSamples, maximumSamples: sampleRate * 8),
            let vector = vector(Array(samples[excerpt])) else { return nil }
        return (vector, Double(excerpt.count) / Double(sampleRate))
    }

    func vector(_ samples: [Float]) -> [Float]? {
        extractor()?.vector(samples)
    }
}

struct SpeakerEmbeddingMetrics {
    var attemptedCalls = 0
    var successfulCalls = 0
    var inferenceSeconds: Double = 0
}

final class SpeakerEmbeddingExtractor {
    private static let metricsLock = NSLock()
    private static var metrics = SpeakerEmbeddingMetrics()

    static var inferenceMetrics: SpeakerEmbeddingMetrics {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return metrics
    }

    static func resetInferenceMetrics() {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        metrics = SpeakerEmbeddingMetrics()
    }

    private static func recordInference(succeeded: Bool, seconds: Double) {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        metrics.attemptedCalls += 1
        if succeeded { metrics.successfulCalls += 1 }
        metrics.inferenceSeconds += seconds
    }

    static let sampleRate = 16000
    static let minimumSamples = 24000
    private let extractor: OpaquePointer

    init(model: URL, numThreads: Int32 = 2) throws {
        guard FileManager.default.fileExists(atPath: model.path) else { throw PisaError.message(L("Не найдены модели разметки голосов")) }
        let threads = max(1, numThreads)
        let extractor = model.path.withCString { path in
            "cpu".withCString { cpu in
                var config = SherpaOnnxSpeakerEmbeddingExtractorConfig()
                config.model = path
                config.num_threads = threads
                config.provider = cpu
                return SherpaOnnxCreateSpeakerEmbeddingExtractor(&config)
            }
        }
        guard let extractor else { throw PisaError.message(L("Не удалось загрузить модели голосов")) }
        self.extractor = extractor
    }

    deinit { SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor) }

    func vector(_ samples: [Float]) -> [Float]? {
        guard samples.count >= Self.minimumSamples,
              let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor) else { return nil }
        defer { SherpaOnnxDestroyOnlineStream(stream) }
        SherpaOnnxOnlineStreamAcceptWaveform(stream, Int32(Self.sampleRate), samples, Int32(samples.count))
        SherpaOnnxOnlineStreamInputFinished(stream)
        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream) != 0 else { return nil }
        let started = ProcessInfo.processInfo.systemUptime
        let computed = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream)
        Self.recordInference(succeeded: computed != nil, seconds: ProcessInfo.processInfo.systemUptime - started)
        guard let vector = computed else { return nil }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(vector) }
        return Array(UnsafeBufferPointer(start: vector, count: Int(SherpaOnnxSpeakerEmbeddingExtractorDim(extractor))))
    }
}
