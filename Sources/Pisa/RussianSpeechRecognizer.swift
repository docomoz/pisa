import Foundation

/// GigaAM-v3 e2e RNNT supplies an independent acoustic hypothesis on CPU.
/// Owned by Transcriber, including during live windows; no network or text LLM.
/// Callers must serialize calls on one instance (e.g. awaiting a detached batch before starting the next).
final class RussianSpeechRecognizer: @unchecked Sendable {
    static let directoryName = "GigaAM-v3"
    static var batchThreadCount: Int32 {
        // 2 threads avoids ONNX Runtime threadpool spin contention in quiet/normal modes.
        2
    }

    static func batchThreadCount(for mode: TranscriptionPerformance.Mode) -> Int32 {
        // 2 threads avoids ONNX Runtime threadpool spin contention on short RNNT chunks
        // and keeps passive-cooled Apple Silicon cooler alongside Metal GPU Parakeet.
        2
    }

    private var recognizer: OpaquePointer?
    private let files: [String]
    private let numThreads: Int32
    private let hotwordsScore: Float
    private let hotwordsCString: UnsafeMutablePointer<CChar>?

    init(directory: URL, numThreads: Int32 = 2, hotwords: [String] = [], hotwordsScore: Float = 1.25) throws {
        let files = ["encoder.int8.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt"]
            .map { directory.appendingPathComponent($0).path }
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else {
            throw PisaError.message("Не найдена модель русской речи")
        }
        let encodedHotwords = hotwords.isEmpty ? "" : Self.encodeHotwords(hotwords, tokensPath: files[3])
        self.files = files
        self.numThreads = max(1, numThreads)
        self.hotwordsScore = hotwordsScore
        self.hotwordsCString = encodedHotwords.isEmpty ? nil : strdup(encodedHotwords)
        guard let created = Self.createRecognizer(files: files, numThreads: self.numThreads,
                                                  useHotwords: !encodedHotwords.isEmpty,
                                                  hotwordsScore: hotwordsScore) else {
            if let hotwordsCString { free(hotwordsCString) }
            throw PisaError.message("Не удалось загрузить модель русской речи")
        }
        self.recognizer = created
    }

    private static func createRecognizer(files: [String], numThreads: Int32, useHotwords: Bool,
                                         hotwordsScore: Float) -> OpaquePointer? {
        let decodingMethod = useHotwords ? "modified_beam_search" : "greedy_search"
        let strings = (files + ["cpu", "nemo_transducer", decodingMethod]).map { strdup($0)! }
        defer { strings.forEach { free($0) } }
        var config = SherpaOnnxOfflineRecognizerConfig()
        config.feat_config.sample_rate = 16000
        config.feat_config.feature_dim = 64
        config.model_config.transducer.encoder = UnsafePointer(strings[0])
        config.model_config.transducer.decoder = UnsafePointer(strings[1])
        config.model_config.transducer.joiner = UnsafePointer(strings[2])
        config.model_config.tokens = UnsafePointer(strings[3])
        config.model_config.provider = UnsafePointer(strings[4])
        config.model_config.model_type = UnsafePointer(strings[5])
        config.model_config.num_threads = numThreads
        config.decoding_method = UnsafePointer(strings[6])
        config.max_active_paths = 2
        if useHotwords {
            config.hotwords_score = hotwordsScore
        }
        return SherpaOnnxCreateOfflineRecognizer(&config)
    }

    /// Free the ONNX session (~350 MB) before Phase C loads Qwen3-ASR. If a rare
    /// contextual retry later needs a fresh acoustic read, it reloads on demand.
    func releaseModel() {
        if let recognizer {
            SherpaOnnxDestroyOfflineRecognizer(recognizer)
            self.recognizer = nil
        }
    }

    private func ensureRecognizer() -> OpaquePointer? {
        if let recognizer { return recognizer }
        let created = Self.createRecognizer(files: files, numThreads: numThreads,
                                            useHotwords: hotwordsCString != nil,
                                            hotwordsScore: hotwordsScore)
        self.recognizer = created
        return created
    }

    deinit {
        releaseModel()
        if let hotwordsCString { free(hotwordsCString) }
    }

    private static func encodeHotwords(_ phrases: [String], tokensPath: String) -> String {
        guard let contents = try? String(contentsOfFile: tokensPath, encoding: .utf8) else { return "" }
        var pieces: Set<String> = []
        var maxLen = 1
        for line in contents.split(whereSeparator: \.isNewline) {
            guard let piece = line.split(separator: " ").first else { continue }
            let token = String(piece)
            pieces.insert(token)
            if token.count > maxLen { maxLen = token.count }
        }
        guard !pieces.isEmpty else { return "" }
        var lines: [String] = []
        for phrase in phrases {
            let words = phrase.lowercased().split(whereSeparator: \.isWhitespace)
            guard !words.isEmpty else { continue }
            var tokenized: [String] = []
            var valid = true
            for word in words {
                let chars = Array("▁" + word)
                var pos = 0
                while pos < chars.count {
                    var matched: String?
                    let upper = min(chars.count, pos + maxLen)
                    for end in stride(from: upper, through: pos + 1, by: -1) {
                        let candidate = String(chars[pos..<end])
                        if pieces.contains(candidate) {
                            matched = candidate
                            pos = end
                            break
                        }
                    }
                    if let matched {
                        tokenized.append(matched)
                    } else {
                        valid = false
                        break
                    }
                }
                if !valid { break }
            }
            if valid, !tokenized.isEmpty {
                lines.append(tokenized.joined(separator: " "))
            }
        }
        return lines.joined(separator: "\n")
    }

    func recognize(_ samples: [Float]) -> String? {
        recognizeDetailed(samples)?.text
    }

    func recognizeDetailed(_ samples: [Float]) -> RecognitionAcousticResult? {
        guard !samples.isEmpty, samples.count <= 16000 * 30,
              let recognizer = ensureRecognizer() else { return nil }
        let stream: OpaquePointer?
        if let hotwordsCString {
            stream = SherpaOnnxCreateOfflineStreamWithHotwords(recognizer, hotwordsCString)
        } else {
            stream = SherpaOnnxCreateOfflineStream(recognizer)
        }
        guard let stream else { return nil }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        SherpaOnnxAcceptWaveformOffline(stream, 16000, samples, Int32(samples.count))
        SherpaOnnxDecodeOfflineStream(recognizer, stream)
        return extractResult(from: stream, sampleCount: samples.count)
    }

    /// Decode multiple clips sequentially without multi-stream padding overhead so
    /// batch mode overlaps CPU GigaAM decoding with GPU Parakeet inference.
    func recognizeBatch(_ clips: [[Float]], chunkSize: Int = 4) -> [RecognitionAcousticResult?] {
        clips.map { recognizeDetailed($0) }
    }

    private func extractResult(from stream: OpaquePointer, sampleCount: Int) -> RecognitionAcousticResult? {
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return nil }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        guard let text = result.pointee.text else { return nil }
        let transcript = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
        let count = Int(result.pointee.count)
        guard count > 0, count <= 100_000, let times = result.pointee.timestamps,
              let pieces = result.pointee.tokens_arr else {
            return RecognitionAcousticResult(text: transcript, words: [])
        }
        var tokens: [String] = []
        var timestamps: [Double] = []
        tokens.reserveCapacity(count)
        timestamps.reserveCapacity(count)
        for index in 0..<count {
            guard let piece = pieces[index] else { return RecognitionAcousticResult(text: transcript, words: []) }
            tokens.append(String(cString: piece))
            timestamps.append(Double(times[index]))
        }
        let words = RecognitionTimedWords.map(text: transcript, tokens: tokens, timestamps: timestamps,
                                               duration: Double(sampleCount) / 16000)
        return RecognitionAcousticResult(text: transcript, words: words)
    }
}
