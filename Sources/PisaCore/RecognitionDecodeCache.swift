import CryptoKit
import Foundation

/// A bounded cache for deterministic Qwen calls made by one recognition session.
/// Raw output is replayed through the same prompt-echo and vocabulary checks.
/// When `retainEvictedResults` is enabled (batch Phase C), heavy reusable audio
/// tensors stay tightly bounded in Metal memory while lightweight decoded text
/// outputs survive across the whole verification pass via SHA-256 PCM digests.
final class RecognitionDecodeCache<Input, Output> {
    private struct Result {
        let context: Data
        let language: Data?
        let maxTokens: Int
        let completedTokens: Int?
        let output: Output
    }

    private final class Clip {
        let digest: Data
        let pcm: Data
        let sampleCost: Int
        let input: Input
        var results: [Result] = []

        init(digest: Data, pcm: Data, sampleCost: Int, input: Input, results: [Result] = []) {
            self.digest = digest
            self.pcm = pcm
            self.sampleCost = sampleCost
            self.input = input
            self.results = results
        }
    }

    // A short input is padded by the encoder. Charge at least one second of
    // the sample budget per clip in addition to the limit on retained wrappers.
    private let sampleRate = 16_000
    private let sampleBudget: Int
    private let clipLimit: Int
    private let resultLimit: Int
    private let retainEvictedResults: Bool
    private let archivedClipLimit: Int
    private var clips: [Clip] = []
    private var archivedResults: [Data: [Result]] = [:]
    private var archivedOrder: [Data] = []
    private var retainedSamples = 0
    private(set) var hitCount = 0

    init(clipLimit: Int = 32, sampleBudget: Int = 120 * 16_000, resultLimit: Int = 8,
         retainEvictedResults: Bool = false, archivedClipLimit: Int = 2048) {
        self.clipLimit = max(1, clipLimit)
        self.sampleBudget = max(16_000, sampleBudget)
        self.resultLimit = max(1, resultLimit)
        self.retainEvictedResults = retainEvictedResults
        self.archivedClipLimit = max(64, archivedClipLimit)
    }

    static func batchVerification(memoryPolicy: SystemMemoryPolicy = .current) -> RecognitionDecodeCache<Input, Output> {
        RecognitionDecodeCache(clipLimit: memoryPolicy.verificationCacheClipLimit,
                               sampleBudget: memoryPolicy.verificationCacheSampleBudget,
                               retainEvictedResults: true)
    }

    private static func matchIndex(in results: [Result], promptBytes: Data, languageBytes: Data?, maxTokens: Int) -> Int? {
        results.firstIndex { result in
            guard result.context == promptBytes, result.language == languageBytes else { return false }
            if result.maxTokens == maxTokens { return true }
            // The greedy sequence up to its stop token is independent of
            // the limit. A clipped result can only serve its original cap.
            return result.completedTokens.map { $0 < maxTokens } ?? false
        }
    }

    private func archive(_ clip: Clip) {
        guard retainEvictedResults, !clip.results.isEmpty else { return }
        archivedOrder.removeAll { $0 == clip.digest }
        archivedOrder.append(clip.digest)
        while archivedOrder.count > archivedClipLimit {
            let oldest = archivedOrder.removeFirst()
            archivedResults.removeValue(forKey: oldest)
        }
        archivedResults[clip.digest] = clip.results
    }

    func value(samples: [Float], context: String, language: String?, maxTokens: Int,
               prepare: () -> Input, generate: (Input) throws -> Output,
               completedTokens: (Output) -> Int?) rethrows -> Output {
        // An oversize recording must not evict every reusable short reply.
        guard samples.count <= sampleBudget else { return try generate(prepare()) }

        // Exact bytes distinguish signed zero and NaN payloads, as well as
        // canonically equivalent Unicode strings with different tokenizer input.
        let pcm = samples.withUnsafeBytes { Data($0) }
        let digest = retainEvictedResults ? Data(SHA256.hash(data: pcm)) : Data()
        let promptBytes = Data(context.utf8)
        let languageBytes = language.map { Data($0.utf8) }
        let clip: Clip
        if let index = clips.firstIndex(where: { $0.pcm == pcm }) {
            clip = clips.remove(at: index)
            clips.append(clip)
            if let index = Self.matchIndex(in: clip.results, promptBytes: promptBytes,
                                           languageBytes: languageBytes, maxTokens: maxTokens) {
                let result = clip.results.remove(at: index)
                clip.results.append(result)
                hitCount += 1
                return result.output
            }
        } else {
            if retainEvictedResults, var archived = archivedResults[digest],
               let index = Self.matchIndex(in: archived, promptBytes: promptBytes,
                                           languageBytes: languageBytes, maxTokens: maxTokens) {
                let result = archived.remove(at: index)
                archived.append(result)
                archivedResults[digest] = archived
                hitCount += 1
                return result.output
            }
            let cost = max(sampleRate, samples.count)
            while clips.count >= clipLimit || retainedSamples + cost > sampleBudget {
                let evicted = clips.removeFirst()
                retainedSamples -= evicted.sampleCost
                archive(evicted)
            }
            let restored: [Result]
            if retainEvictedResults, let archived = archivedResults.removeValue(forKey: digest) {
                archivedOrder.removeAll { $0 == digest }
                restored = archived
            } else {
                restored = []
            }
            clip = Clip(digest: digest, pcm: pcm, sampleCost: cost, input: prepare(), results: restored)
            clips.append(clip)
            retainedSamples += cost
        }

        let output = try generate(clip.input)
        let count = completedTokens(output).flatMap { $0 >= 0 && $0 < maxTokens ? $0 : nil }
        if clip.results.count >= resultLimit { clip.results.removeFirst() }
        clip.results.append(Result(context: promptBytes, language: languageBytes, maxTokens: maxTokens,
                                   completedTokens: count, output: output))
        return output
    }
}
