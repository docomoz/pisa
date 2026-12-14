import Foundation
import MLX
import MLXAudioSTT

/// Actor-confined models for one meeting/live session. Parakeet always owns the
/// first pass; Qwen is loaded only after a concrete verification plan exists.
/// In batch mode (`keepPrimaryResident == false`), Parakeet is explicitly unloaded
/// before Qwen loads so both large MLX models never coexist in unified memory.
final class ParakeetRecognitionSession {
    private var loadedPrimary: ParakeetModel?
    let primaryDirectory: URL
    let verifierDirectory: URL
    let computeDType: DType
    let keepPrimaryResident: Bool
    let memoryPolicy: SystemMemoryPolicy
    private let scopedVerifierDirectory: URL
    private let verifierScopeGranted: Bool
    let verificationCache: RecognitionDecodeCache<Qwen3ASRReusableAudio, STTOutput>
    private var loadedVerifier: Qwen3ASRModel?
    private(set) var verifierLoadCount = 0
    private(set) var verifierLoadSeconds: Double = 0
    private(set) var primaryLoadSeconds: Double
    private let verifierConfigured: Bool
    private(set) var verifierLoadFailures = 0
    private var verifierUnavailable = false
    struct VerifierUnavailable: Error {}
    var canVerify: Bool { verifierConfigured && !verifierUnavailable }
    var isPrimaryLoaded: Bool { loadedPrimary != nil }
    var isVerifierLoaded: Bool { loadedVerifier != nil }
    var loadedPrimaryIdentity: ObjectIdentifier? { loadedPrimary.map(ObjectIdentifier.init) }

    private static func makeVerificationCache(keepPrimaryResident: Bool, memoryPolicy: SystemMemoryPolicy) -> RecognitionDecodeCache<Qwen3ASRReusableAudio, STTOutput> {
        keepPrimaryResident
            ? RecognitionDecodeCache<Qwen3ASRReusableAudio, STTOutput>()
            : .batchVerification(memoryPolicy: memoryPolicy)
    }

    init(primaryDirectory: URL, verifierDirectory: URL, computeDType: DType = .bfloat16,
         keepPrimaryResident: Bool = true, preloadPrimary: Bool = true,
         memoryPolicy: SystemMemoryPolicy = .current) throws {
        self.primaryDirectory = primaryDirectory.standardizedFileURL
        self.verifierDirectory = verifierDirectory.standardizedFileURL
        self.computeDType = computeDType
        self.keepPrimaryResident = keepPrimaryResident
        self.memoryPolicy = memoryPolicy
        self.verificationCache = Self.makeVerificationCache(keepPrimaryResident: keepPrimaryResident, memoryPolicy: memoryPolicy)
        scopedVerifierDirectory = verifierDirectory
        let granted = verifierDirectory.startAccessingSecurityScopedResource()
        verifierScopeGranted = granted
        verifierConfigured = SpeechModelFiles.isUsable(at: verifierDirectory, kind: .qwen)
        if !keepPrimaryResident {
            Memory.cacheLimit = memoryPolicy.mlxPrimaryCacheLimitBytes
        }
        if preloadPrimary {
            let began = ProcessInfo.processInfo.systemUptime
            do {
                loadedPrimary = try ParakeetModel.fromDirectory(primaryDirectory, computeDType: computeDType)
            } catch {
                if granted { verifierDirectory.stopAccessingSecurityScopedResource() }
                throw error
            }
            primaryLoadSeconds = ProcessInfo.processInfo.systemUptime - began
        } else {
            loadedPrimary = nil
            primaryLoadSeconds = 0
        }
    }

    deinit {
        loadedPrimary = nil
        loadedVerifier = nil
        Memory.clearCache()
        if verifierScopeGranted { scopedVerifierDirectory.stopAccessingSecurityScopedResource() }
    }

    func primaryModel() throws -> ParakeetModel {
        if let loadedPrimary { return loadedPrimary }
        if !keepPrimaryResident {
            if loadedVerifier != nil { releaseVerifier() }
            Memory.cacheLimit = memoryPolicy.mlxPrimaryCacheLimitBytes
        }
        let began = ProcessInfo.processInfo.systemUptime
        let model = try ParakeetModel.fromDirectory(primaryDirectory, computeDType: computeDType)
        primaryLoadSeconds += ProcessInfo.processInfo.systemUptime - began
        loadedPrimary = model
        return model
    }

    func releasePrimary() {
        guard loadedPrimary != nil else { return }
        loadedPrimary = nil
        Memory.clearCache()
    }

    func releaseVerifier() {
        verificationCache.releaseInputs()
        loadedVerifier = nil
        Memory.clearCache()
    }

    func verifier() async throws -> Qwen3ASRModel {
        try Task.checkCancellation()
        if let loadedVerifier { return loadedVerifier }
        guard canVerify else { throw VerifierUnavailable() }
        // In batch mode never hold Parakeet and Qwen simultaneously in unified memory,
        // and cap MLX Metal allocator cache so unified memory stays within budget.
        if !keepPrimaryResident {
            releasePrimary()
            Memory.cacheLimit = memoryPolicy.mlxVerifierCacheLimitBytes
        }
        let began = ProcessInfo.processInfo.systemUptime
        verifierLoadCount += 1
        defer { verifierLoadSeconds += ProcessInfo.processInfo.systemUptime - began }
        let model: Qwen3ASRModel
        do {
            model = try await Qwen3ASRModel.fromModelDirectory(verifierDirectory)
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            // A broken optional verifier must not discard a successful primary
            // pass, nor be loaded again for every remaining speech region.
            verifierUnavailable = true
            verifierLoadFailures += 1
            throw VerifierUnavailable()
        }
        try Task.checkCancellation()
        loadedVerifier = model
        return model
    }

    // Language is intentionally nil: Parakeet echoes this parameter without
    // detecting/conditioning language. Never treat its default "en" as evidence.
    static var primaryParameters: STTGenerateParameters {
        STTGenerateParameters(language: nil, chunkDuration: 30)
    }

    struct PrimaryTimedOutput {
        let output: STTOutput
        let words: [RecognitionTimedWord]
    }

    func generate(_ samples: [Float]) -> STTOutput {
        guard let model = try? primaryModel() else {
            return STTOutput(text: "", segments: nil, language: nil)
        }
        return model.generate(audio: MLXArray(samples),
                              generationParameters: Self.primaryParameters)
    }

    func generateTimed(_ samples: [Float]) -> PrimaryTimedOutput {
        guard let model = try? primaryModel() else {
            return PrimaryTimedOutput(output: STTOutput(text: "", segments: nil, language: nil), words: [])
        }
        let result = model.generateAligned(audio: MLXArray(samples),
                                           generationParameters: Self.primaryParameters)
        let output = STTOutput(text: result.text, segments: result.segments, language: Self.primaryParameters.language)
        let tokens = result.sentences.flatMap(\.tokens).map { ($0.text, $0.start, $0.end) }
        let duration = Double(samples.count) / 16_000.0
        let words = RecognitionTimedWords.mapParakeetTokens(text: output.text, tokens: tokens, duration: duration)
        return PrimaryTimedOutput(output: output, words: words)
    }

    // Batch Phase B intentionally uses serial B=1 `generate(_:)` instead of `generateBatch`:
    // `mlx-audio-swift` `generateBatch` triggers per-shape Metal recompilation and right-padding artifacts on mixed-length clips.
    func generateBatch(_ clips: [[Float]]) throws -> [STTOutput] {
        guard !clips.isEmpty else { return [] }
        let model = try primaryModel()
        if clips.count == 1 || clips.contains(where: { $0.count > 16_000 * 30 }) {
            return clips.map {
                model.generate(audio: MLXArray($0), generationParameters: Self.primaryParameters)
            }
        }
        let arrays = clips.map { MLXArray($0) }
        return try model.generateBatch(audios: arrays, generationParameters: Self.primaryParameters)
    }
}
