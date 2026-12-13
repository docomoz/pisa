import Foundation

/// An in-progress batch is separate from the meeting's last finished transcript.
final class BatchTranscriptionCheckpoint: Codable {
    struct Inputs: Codable, Equatable {
        struct FileStamp: Codable, Equatable {
            var size: Int?
            var modifiedAt: Date?

            init(_ url: URL) throws {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                size = (attributes[.size] as? NSNumber)?.intValue
                modifiedAt = attributes[.modificationDate] as? Date
            }
        }

        struct Track: Codable, Equatable {
            var name: String
            var offset: Double
            var stamp: FileStamp
        }

        var tracks: [Track]
        var modelPath: String
        var build: String
        var modelFiles: [String: FileStamp]
        var vocabulary: String
        var variants: [String: [String]]

        init(files: [(URL, Double)], model: URL, vocabulary: String, variants: [String: [String]],
             build: String = "", supportingModels: [URL] = []) throws {
            tracks = try files.map { url, offset in
                Track(name: url.lastPathComponent, offset: offset, stamp: try FileStamp(url))
            }
            modelPath = model.standardizedFileURL.path
            self.build = build
            modelFiles = [:]
            let files = ["model.safetensors", "config.json", "tokenizer_config.json", "tokenizer.json", "vocab.json", "merges.txt"]
                .map { model.appendingPathComponent($0) }
            for url in files + supportingModels {
                modelFiles[url.path] = try? FileStamp(url)
            }
            self.vocabulary = vocabulary
            self.variants = variants
        }
    }

    final class FirstPass: Codable {
        struct RecoveredAudio: Codable {
            var gap: Range<Double>
            var evidence: Range<Double>
        }

        struct BoundaryReplay: Codable {
            let leftID: UUID
            let samples: Range<Int>
            let acoustic: RecognitionAcousticResult
            let primary: String?
            var isRecoveredDuplicate: Bool? = nil
        }

        struct DeferredInput: Codable, Equatable {
            let primaryText: String
            let acoustic: RecognitionAcousticResult?
            let speechStart: Double
            let duration: Double
        }

        var segments: [TranscriptSegment] = []
        var backchannels: [UUID: String] = [:]
        var lexicalBackchannels: [UUID: String] = [:]
        var uncertainShortLanguage: Set<UUID> = []
        var hypotheses: [UUID: RecognitionAcousticResult] = [:]
        var bounds: [UUID: Range<Double>] = [:]
        var recoveredAudio: [UUID: RecoveredAudio] = [:]
        var boundaryReplays: [UUID: BoundaryReplay] = [:]
        var boundaryPreparationComplete = false
        var pendingFirstPassVerification: Set<UUID> = []
        var removedSegmentIDs: Set<UUID> = []
        var scriptReadings: [UUID: RecognitionContext.ContextualScriptRepair.IsolatedReading] = [:]
        var verifiedPromptTerms: [UUID: Set<String>] = [:]
        var expandedRanges: [UUID: Range<Int>] = [:]
        var deferredInputs: [UUID: DeferredInput] = [:]

        private enum CodingKeys: String, CodingKey {
            case segments, backchannels, lexicalBackchannels, uncertainShortLanguage, hypotheses, bounds, recoveredAudio, boundaryReplays
            case boundaryPreparationComplete
            case pendingFirstPassVerification
            case removedSegmentIDs, scriptReadings, verifiedPromptTerms, expandedRanges, deferredInputs
        }

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            segments = try container.decode([TranscriptSegment].self, forKey: .segments)
            backchannels = try container.decode([UUID: String].self, forKey: .backchannels)
            lexicalBackchannels = try container.decodeIfPresent([UUID: String].self, forKey: .lexicalBackchannels) ?? [:]
            uncertainShortLanguage = try container.decodeIfPresent(Set<UUID>.self, forKey: .uncertainShortLanguage) ?? []
            hypotheses = try container.decode([UUID: RecognitionAcousticResult].self, forKey: .hypotheses)
            bounds = try container.decode([UUID: Range<Double>].self, forKey: .bounds)
            recoveredAudio = try container.decode([UUID: RecoveredAudio].self, forKey: .recoveredAudio)
            boundaryReplays = try container.decodeIfPresent([UUID: BoundaryReplay].self, forKey: .boundaryReplays) ?? [:]
            boundaryPreparationComplete = try container.decodeIfPresent(Bool.self, forKey: .boundaryPreparationComplete) ?? false
            pendingFirstPassVerification = try container.decodeIfPresent(Set<UUID>.self, forKey: .pendingFirstPassVerification) ?? []
            removedSegmentIDs = try container.decodeIfPresent(Set<UUID>.self, forKey: .removedSegmentIDs) ?? []
            scriptReadings = try container.decodeIfPresent(
                [UUID: RecognitionContext.ContextualScriptRepair.IsolatedReading].self, forKey: .scriptReadings) ?? [:]
            verifiedPromptTerms = try container.decodeIfPresent([UUID: Set<String>].self, forKey: .verifiedPromptTerms) ?? [:]
            expandedRanges = try container.decodeIfPresent([UUID: Range<Int>].self, forKey: .expandedRanges) ?? [:]
            deferredInputs = try container.decodeIfPresent([UUID: DeferredInput].self, forKey: .deferredInputs) ?? [:]
        }

        func completeDeferredVerification(at index: Int, text: String?, independentLanguage: Bool? = nil,
                                          scriptReading: RecognitionContext.ContextualScriptRepair.IsolatedReading? = nil,
                                          verifiedPromptTerms terms: Set<String> = []) {
            let id = segments[index].id
            if let text {
                segments[index].text = text
                segments[index].independentRecognitionLanguage = independentLanguage
                if let scriptReading { scriptReadings[id] = scriptReading }
                if !terms.isEmpty { verifiedPromptTerms[id, default: []].formUnion(terms) }
            } else {
                // Keep the segment available to the jobs that follow until the whole pass is done.
                removedSegmentIDs.insert(id)
            }
            pendingFirstPassVerification.remove(id)
            deferredInputs[id] = nil
        }

        func finishDeferredVerification() {
            removeSegments(withIDs: removedSegmentIDs)
            expandedRanges.removeAll()
            deferredInputs.removeAll()
        }

        func removeMetadata(for id: UUID) {
            backchannels[id] = nil
            lexicalBackchannels[id] = nil
            uncertainShortLanguage.remove(id)
            hypotheses[id] = nil
            bounds[id] = nil
            recoveredAudio[id] = nil
            boundaryReplays[id] = nil
            boundaryReplays = boundaryReplays.filter { $0.value.leftID != id }
            pendingFirstPassVerification.remove(id)
            removedSegmentIDs.remove(id)
            scriptReadings[id] = nil
            verifiedPromptTerms[id] = nil
            expandedRanges[id] = nil
            deferredInputs[id] = nil
        }

        func removeSegments(withIDs ids: Set<UUID>) {
            guard !ids.isEmpty else { return }
            for id in ids {
                removeMetadata(for: id)
            }
            let previousCount = segments.count
            segments.removeAll { ids.contains($0.id) }
            if segments.count != previousCount { boundaryPreparationComplete = false }
        }
    }

    struct PrecomputedAcousticEntry: Codable, Equatable {
        var result: RecognitionAcousticResult?

        static func == (lhs: PrecomputedAcousticEntry, rhs: PrecomputedAcousticEntry) -> Bool {
            lhs.result?.text == rhs.result?.text && lhs.result?.words == rhs.result?.words
        }
    }

    let inputs: Inputs
    var recognition = FirstPass()
    var rangesCompleted: [String: Int] = [:]
    var completedTracks: Set<String> = []
    var processedMicrophone: String?
    var firstPassComplete = false
    var progress: Double = 0
    private(set) var revisionCount = 0
    private(set) var revisions: [UUID: String] = [:]
    var precomputedAcoustic: [String: PrecomputedAcousticEntry] = [:]
    private var lastSaved: ContinuousClock.Instant?

    private enum CodingKeys: String, CodingKey {
        case inputs, recognition, rangesCompleted, completedTracks, processedMicrophone
        case firstPassComplete, progress, revisionCount, revisions, precomputedAcoustic
    }

    init(inputs: Inputs) { self.inputs = inputs }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputs = try container.decode(Inputs.self, forKey: .inputs)
        recognition = try container.decode(FirstPass.self, forKey: .recognition)
        rangesCompleted = try container.decode([String: Int].self, forKey: .rangesCompleted)
        completedTracks = try container.decode(Set<String>.self, forKey: .completedTracks)
        processedMicrophone = try container.decodeIfPresent(String.self, forKey: .processedMicrophone)
        firstPassComplete = try container.decode(Bool.self, forKey: .firstPassComplete)
        progress = try container.decode(Double.self, forKey: .progress)
        revisionCount = try container.decode(Int.self, forKey: .revisionCount)
        revisions = try container.decode([UUID: String].self, forKey: .revisions)
        precomputedAcoustic = try container.decodeIfPresent([String: PrecomputedAcousticEntry].self, forKey: .precomputedAcoustic) ?? [:]
    }

    func recordPrecomputedAcoustic(_ result: RecognitionAcousticResult?, forKey key: String) {
        precomputedAcoustic[key] = PrecomputedAcousticEntry(result: result)
    }

    func removePrecomputedAcoustic<S: Sequence>(forKeys keys: S) where S.Element == String {
        for key in keys {
            precomputedAcoustic.removeValue(forKey: key)
        }
    }

    func clearPrecomputedAcoustic() {
        precomputedAcoustic.removeAll()
    }

    func trimUncommittedSegments(after count: Int) {
        let safeCount = max(0, count)
        guard safeCount < recognition.segments.count else { return }
        for segment in recognition.segments.dropFirst(safeCount) {
            recognition.removeMetadata(for: segment.id)
        }
        recognition.segments.removeLast(recognition.segments.count - safeCount)
        recognition.boundaryPreparationComplete = false
    }

    /// Returns the exclusive end index for the next batch starting at `start`,
    /// never cutting between adjacent ranges linked by cross-window stitching.
    static func batchEndIndex(
        from start: Int,
        to end: Int,
        limits: TranscriptionPerformance.RecognitionBatchLimits,
        jobCount: (Int) -> Int,
        stitchedWithNext: (Int) -> Bool
    ) -> Int {
        guard start < end else { return start }
        let proposed = limits.endIndex(from: start, to: end, jobCount: jobCount)
        guard proposed < end, stitchedWithNext(proposed - 1) else {
            return proposed
        }
        var back = proposed - 1
        while back > start && stitchedWithNext(back - 1) {
            back -= 1
        }
        if back > start {
            return back
        }
        var forward = proposed
        while forward < end && stitchedWithNext(forward - 1) {
            forward += 1
        }
        return forward
    }

    func recordRevision(index: Int, segment: TranscriptSegment, text: String, progress: Double) {
        if text != segment.text { revisions[segment.id] = text }
        revisionCount = max(revisionCount, index + 1)
        self.progress = max(self.progress, progress)
    }

    func recordRevisionUpdate(segment: TranscriptSegment, text: String) {
        if text != segment.text {
            revisions[segment.id] = text
        } else {
            revisions[segment.id] = nil
        }
    }

    static func load(from url: URL) throws -> BatchTranscriptionCheckpoint? {
        do {
            let data = try Data(contentsOf: url)
            return try PropertyListDecoder().decode(Self.self, from: data)
        } catch is DecodingError {
            return nil // An incompatible or damaged checkpoint can be recreated from audio.
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    func save(to url: URL, force: Bool = true) throws {
        let now = ContinuousClock.now
        if !force, let lastSaved, now - lastSaved < .seconds(3) { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
        lastSaved = now
    }
}
