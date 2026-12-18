import Darwin
import Dispatch
import Foundation
import AVFoundation
import Synchronization
import MLX
import MLXAudioSTT
import os

/// All inference stays on one actor. A model is released after each meeting.
actor Transcriber {
    private typealias IsolatedScriptReading = RecognitionContext.ContextualScriptRepair.IsolatedReading
    enum WindowBoundaryCheck: Sendable {
        case lookahead(LiveTranscriptionSchedule.Window)
        case nominal(LiveTranscriptionSchedule.Window, isMic: Bool)
    }

    struct WindowPass: Sendable {
        enum Retry: Sendable {
            case withoutLookahead(isMic: Bool)
            case withLookahead
        }
        var segments: [TranscriptSegment] = []
        var retry: Retry?
    }

    private final class MemoryPressureMonitor: @unchecked Sendable {
        private let source: DispatchSourceMemoryPressure
        private let pendingClear = Atomic<Bool>(false)
        private let level = Atomic<Int>(MemoryPressureLevel.normal.rawValue)

        var currentLevel: MemoryPressureLevel {
            MemoryPressureLevel(rawValue: level.load(ordering: .acquiring)) ?? .normal
        }

        init() {
            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.normal, .warning, .critical],
                queue: .global(qos: .utility)
            )
            self.source = source
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let data = self.source.data
                if data.contains(.critical) {
                    self.level.store(MemoryPressureLevel.critical.rawValue, ordering: .releasing)
                    malloc_zone_pressure_relief(nil, 0)
                    self.pendingClear.store(true, ordering: .relaxed)
                } else if data.contains(.warning) {
                    self.level.store(MemoryPressureLevel.warning.rawValue, ordering: .releasing)
                    malloc_zone_pressure_relief(nil, 0)
                    self.pendingClear.store(true, ordering: .relaxed)
                } else if data.contains(.normal) {
                    self.level.store(MemoryPressureLevel.normal.rawValue, ordering: .releasing)
                }
            }
            source.resume()
        }

        func consumePendingClear() -> Bool {
            pendingClear.exchange(false, ordering: .acquiringAndReleasing)
        }

        func cancel() {
            source.cancel()
        }

        deinit {
            source.cancel()
        }
    }

    private let defaultMemoryPolicy: SystemMemoryPolicy

    init(memoryPolicy: SystemMemoryPolicy = .current) {
        self.defaultMemoryPolicy = memoryPolicy
    }

    private var liveModel: ParakeetRecognitionSession?
    private var liveActivity: SpeechDetector?
    private var liveVoices: SpeakerEngine?
    private var liveRussian: RussianSpeechRecognizer?
    private var liveMemoryPressureMonitor: MemoryPressureMonitor?
    private var batchMemoryPressureMonitor: MemoryPressureMonitor?
    private var trackReaders: [URL: PreparedTrackReader] = [:]
    private var precomputedPrimary: [AudioFingerprint: String] = [:]
    // A completed decode can legitimately abstain. Cache that outcome as well.
    private var precomputedAcoustic: [AudioFingerprint: RecognitionAcousticResult?] = [:]
    private struct PendingLiveLanguageEvidence {
        var backchannels: [UUID: String] = [:]
        var lexicalBackchannels: [UUID: String] = [:]
        var uncertainShortLanguage: Set<UUID> = []
        var segmentsByID: [UUID: TranscriptSegment] = [:]

        mutating func reset() {
            backchannels.removeAll()
            lexicalBackchannels.removeAll()
            uncertainShortLanguage.removeAll()
            segmentsByID.removeAll()
        }

        mutating func prune(after maxEnd: Double, olderThan minEnd: Double) {
            let staleIDs = segmentsByID.values.compactMap { segment -> UUID? in
                (segment.end > maxEnd + 0.01 || segment.end < minEnd) ? segment.id : nil
            }
            for id in staleIDs {
                segmentsByID.removeValue(forKey: id)
                backchannels.removeValue(forKey: id)
                lexicalBackchannels.removeValue(forKey: id)
                uncertainShortLanguage.remove(id)
            }
        }

        func snapshot() -> BatchTranscriptionCheckpoint.FirstPass? {
            guard !segmentsByID.isEmpty else { return nil }
            let evidence = BatchTranscriptionCheckpoint.FirstPass()
            evidence.segments = Array(segmentsByID.values)
            evidence.backchannels = backchannels
            evidence.lexicalBackchannels = lexicalBackchannels
            evidence.uncertainShortLanguage = uncertainShortLanguage
            return evidence
        }
    }

    // Disabled after B837E9CE profiling showed FirstPassCrop increased net Qwen latency via fallbacks.
    private static let enableFirstPassCrop = false
    private var recentLanguageSegments: [TranscriptSegment] = []
    private var pendingLiveLanguage = PendingLiveLanguageEvidence()
    private var previousLiveCacheLimit: Int?
    private var activeShortDecodes = 0
    private var vocabularySource: String?
    private var learnedHintsSource: [String: [String]] = [:]
    private var spokenVocabulary = SpokenVocabulary("")
    private var contextDiagnostics: [[String: String]] = []
    func recognitionContextDiagnostics() -> [[String: String]] { contextDiagnostics }

    private var performanceDiagnostics: [String: Double]?

    private enum C1PreFilter: String, CaseIterable {
        case technicalTerm, mixedWord, scriptReread, russianRereadAlternative
        case fillerAlternative, russianTurn, expandedShortTurn
    }

    private enum C1CallReason: String, CaseIterable {
        case firstPassCrop, firstPassOovCrop, firstPassFullDirect, firstPassFullAfterCropFallback, firstPassOovFull
        case postFocusedName, postCyrillicName, postNumericRepair, postNumericEnding, postTechnologyHint
        case earlyScriptSpelling, earlyForeignFallback, earlyFormattedLatin, earlyNumberMagnitude
        case earlyFiller, earlySparseLatin, earlyMixedFragment, earlyLexicalOrScript
        case earlyShortLatinRecheck, earlyEmbeddedLatin, earlySharedAlphabet, earlyShortRussian
    }

    private enum C1CropSkipReason: String, CaseIterable {
        case durationUnderMin, noAcousticWords, invalidWordTimings, tooFewTokens
        case noAgreeingIslands, tooFewMatchedAnchors, tooManyIslands, sentenceBoundsMismatch
        case noAnchors, singleWordKnownRussian, literalOverlap
        case windowBudgetExceededSingleConfig, windowBudgetExceeded, emptyWindows
        case projectedAcousticDroppedWords, cyrillicSitesNotCovered, oovNoWindows, duration2To5s

        init(_ reason: FirstPassCrop.PlanSkipReason) {
            switch reason {
            case .durationUnderMin: self = .durationUnderMin
            case .noAcousticWords: self = .noAcousticWords
            case .invalidWordTimings: self = .invalidWordTimings
            case .tooFewTokens: self = .tooFewTokens
            case .noAgreeingIslands: self = .noAgreeingIslands
            case .tooFewMatchedAnchors: self = .tooFewMatchedAnchors
            case .tooManyIslands: self = .tooManyIslands
            case .sentenceBoundsMismatch: self = .sentenceBoundsMismatch
            case .noAnchors: self = .noAnchors
            case .singleWordKnownRussian: self = .singleWordKnownRussian
            case .literalOverlap: self = .literalOverlap
            case .windowBudgetExceededSingleConfig: self = .windowBudgetExceededSingleConfig
            case .windowBudgetExceeded: self = .windowBudgetExceeded
            case .emptyWindows: self = .emptyWindows
            }
        }
    }

    private enum C1CropFallbackReason: String, CaseIterable {
        case nonRussianLanguage, maxTokensHit, promptEcho, spliceFailed, revisedTextRejected
        case oovAnchorFailed, oovRevisedRejected
    }

    private struct C1CallStats {
        var count = 0
        var qwenSeconds = 0.0
        var audioSeconds = 0.0
    }

    private enum C1Aggregate: Int {
        case interim, phaseEnd, batchEnd
    }

    private struct C1Diagnostics {
        var started: TimeInterval?
        var totalSeconds = 0.0
        var deferredJobs = 0
        var completedJobs = 0
        var jobsWithQwenCalls = 0
        var jobCalledQwen = false
        var qwenCalls = 0
        var qwenSeconds = 0.0
        var qwenAudioSeconds = 0.0
        var qwenCropCalls = 0
        var qwenFullCalls = 0
        var qwenCacheHits = 0
        var qwenPromptEchoRetries = 0
        var paceSeconds = 0.0
        var primaryCacheMissWhileVerifierLoaded = 0
        var peakThermalState = 0
        var preFilterSkips: [C1PreFilter: Int] = [:]
        var callStats: [C1CallReason: C1CallStats] = [:]
        var cropSkips: [C1CropSkipReason: Int] = [:]
        var cropFallbacks: [C1CropFallbackReason: Int] = [:]
        var cropAcceptedJobs = 0
        var cropFallbackPartialSuccessJobs = 0
        var acousticMissCallers: [String: Int] = [:]
    }

    private static let transcriptionLog = Logger(subsystem: "com.docomoz.pisa", category: "transcription")
    private var c1Diagnostics = C1Diagnostics()
    private var batchRecognitionSession: ObjectIdentifier?

    private func updateC1PeakThermal() {
        c1Diagnostics.peakThermalState = max(
            c1Diagnostics.peakThermalState,
            ProcessInfo.processInfo.thermalState.rawValue
        )
    }

    private func beginC1() {
        c1Diagnostics.started = ProcessInfo.processInfo.systemUptime
        updateC1PeakThermal()
    }

    private func beginC1Job() { c1Diagnostics.jobCalledQwen = false }

    private func finishC1Job() {
        updateC1PeakThermal()
        c1Diagnostics.completedJobs += 1
        if c1Diagnostics.completedJobs.isMultiple(of: 100) { recordC1Aggregate(.interim) }
    }

    private func endC1() {
        guard let started = c1Diagnostics.started else { return }
        updateC1PeakThermal()
        c1Diagnostics.totalSeconds = ProcessInfo.processInfo.systemUptime - started
        c1Diagnostics.started = nil
        recordC1Aggregate(.phaseEnd)
    }

    private func recordC1QwenCall(sampleCount: Int, isCrop: Bool, reason: C1CallReason?, seconds: TimeInterval) {
        if !c1Diagnostics.jobCalledQwen {
            c1Diagnostics.jobCalledQwen = true
            c1Diagnostics.jobsWithQwenCalls += 1
        }
        let audioSeconds = Double(sampleCount) / 16_000
        c1Diagnostics.qwenCalls += 1
        c1Diagnostics.qwenSeconds += seconds
        c1Diagnostics.qwenAudioSeconds += audioSeconds
        if isCrop { c1Diagnostics.qwenCropCalls += 1 }
        else { c1Diagnostics.qwenFullCalls += 1 }
        if let reason {
            var stats = c1Diagnostics.callStats[reason, default: C1CallStats()]
            stats.count += 1
            stats.qwenSeconds += seconds
            stats.audioSeconds += audioSeconds
            c1Diagnostics.callStats[reason] = stats
        }
    }

    private func recordC1Aggregate(_ aggregate: C1Aggregate) {
        let c1 = c1Diagnostics
        let totalSeconds = c1.started.map { ProcessInfo.processInfo.systemUptime - $0 } ?? c1.totalSeconds
        let skips = c1.preFilterSkips.values.reduce(0, +)
        let cropFallbacksTotal = c1.cropFallbacks.values.reduce(0, +)
        func skipCount(_ reason: C1PreFilter) -> Int { c1.preFilterSkips[reason, default: 0] }

        if performanceDiagnostics != nil {
            let metrics: [String: Double] = [
                "c1TotalSeconds": totalSeconds,
                "c1DeferredJobs": Double(c1.deferredJobs),
                "c1CompletedJobs": Double(c1.completedJobs),
                "c1JobsWithQwenCalls": Double(c1.jobsWithQwenCalls),
                "c1QwenCalls": Double(c1.qwenCalls),
                "c1QwenSeconds": c1.qwenSeconds,
                "c1QwenAudioSeconds": c1.qwenAudioSeconds,
                "c1QwenCropCalls": Double(c1.qwenCropCalls),
                "c1QwenFullCalls": Double(c1.qwenFullCalls),
                "c1QwenCacheHits": Double(c1.qwenCacheHits),
                "c1QwenPromptEchoRetries": Double(c1.qwenPromptEchoRetries),
                "c1PaceSeconds": c1.paceSeconds,
                "primaryCacheMissWhileVerifierLoaded": Double(c1.primaryCacheMissWhileVerifierLoaded),
                "c1PeakThermalState": Double(c1.peakThermalState),
                "c1PreFilterSkips": Double(skips)
            ]
            performanceDiagnostics?.merge(metrics) { _, snapshot in snapshot }
            for reason in C1PreFilter.allCases {
                let suffix = reason.rawValue.prefix(1).uppercased() + reason.rawValue.dropFirst()
                performanceDiagnostics?["c1PreFilterSkips" + suffix] = Double(skipCount(reason))
            }
            for (reason, stats) in c1.callStats where stats.count > 0 {
                performanceDiagnostics?["c1CallCount_" + reason.rawValue] = Double(stats.count)
                performanceDiagnostics?["c1CallSec_" + reason.rawValue] = stats.qwenSeconds
                performanceDiagnostics?["c1CallAudioSec_" + reason.rawValue] = stats.audioSeconds
            }
            for (reason, count) in c1.cropSkips where count > 0 {
                performanceDiagnostics?["c1CropSkip_" + reason.rawValue] = Double(count)
            }
            for (reason, count) in c1.cropFallbacks where count > 0 {
                performanceDiagnostics?["c1CropFallback_" + reason.rawValue] = Double(count)
            }
            if c1.cropFallbackPartialSuccessJobs > 0 {
                performanceDiagnostics?["c1CropFallbackPartialSuccessJobs"] = Double(c1.cropFallbackPartialSuccessJobs)
            }
            for (caller, count) in c1.acousticMissCallers where count > 0 {
                performanceDiagnostics?["c1AcousticMiss_" + caller] = Double(count)
            }
        }

        // Scope 0 is an interim C1 snapshot, 1 closes C1 and 2 closes the batch.
        Self.transcriptionLog.notice("""
            C1 scope=\(aggregate.rawValue, privacy: .public) \
            jobs=\(c1.completedJobs, privacy: .public)/\(c1.deferredJobs, privacy: .public) seconds=\(totalSeconds, format: .fixed(precision: 2), privacy: .public) \
            jobsWithQwen=\(c1.jobsWithQwenCalls, privacy: .public) qwen=\(c1.qwenCalls, privacy: .public) \
            qwenSeconds=\(c1.qwenSeconds, format: .fixed(precision: 2), privacy: .public) audioSeconds=\(c1.qwenAudioSeconds, format: .fixed(precision: 2), privacy: .public) \
            crop=\(c1.qwenCropCalls, privacy: .public) full=\(c1.qwenFullCalls, privacy: .public) \
            cropAccepted=\(c1.cropAcceptedJobs, privacy: .public) cropFallback=\(cropFallbacksTotal, privacy: .public) \
            hits=\(c1.qwenCacheHits, privacy: .public) echoRetries=\(c1.qwenPromptEchoRetries, privacy: .public) \
            paceSeconds=\(c1.paceSeconds, format: .fixed(precision: 2), privacy: .public) primaryMiss=\(c1.primaryCacheMissWhileVerifierLoaded, privacy: .public) \
            peakThermal=\(c1.peakThermalState, privacy: .public) \
            skips=\(skips, privacy: .public) technicalTerm=\(skipCount(.technicalTerm), privacy: .public) \
            mixedWord=\(skipCount(.mixedWord), privacy: .public) script=\(skipCount(.scriptReread), privacy: .public) \
            russianAlternative=\(skipCount(.russianRereadAlternative), privacy: .public) filler=\(skipCount(.fillerAlternative), privacy: .public) \
            russianTurn=\(skipCount(.russianTurn), privacy: .public) expanded=\(skipCount(.expandedShortTurn), privacy: .public)
            """)
    }

    func resetRecognitionPerformanceDiagnostics() {
        performanceDiagnostics = Dictionary(uniqueKeysWithValues:
            ["parakeet", "qwen", "giga", "parakeetLoad", "qwenLoad", "speakerLoad", "gigaLoad", "diarization"].flatMap { [$0 + "Calls", $0 + "Seconds"] }
                .map { ($0, 0.0) })
        performanceDiagnostics?["qwenLoadFailures"] = 0
        performanceDiagnostics?["acousticCacheMissWhileVerifierLoaded"] = 0
        performanceDiagnostics?["acousticModelReleasedWhileVerifierLoaded"] = 0
        for phase in ["firstPassTotal", "recognizeTotal", "contextTotal", "finalizationTotal"] {
            for metric in ["Calls", "Seconds", "UnaccountedSeconds"] { performanceDiagnostics?[phase + metric] = 0 }
        }
    }
    func recognitionPerformanceDiagnostics() -> [String: Double] { performanceDiagnostics ?? [:] }

    private func currentMemoryPressure() -> MemoryPressureLevel {
        let liveLevel = liveMemoryPressureMonitor?.currentLevel ?? .normal
        let batchLevel = batchMemoryPressureMonitor?.currentLevel ?? .normal
        return liveLevel.rawValue >= batchLevel.rawValue ? liveLevel : batchLevel
    }

    private func drainMemoryPressureCacheFlush() {
        let livePending = liveMemoryPressureMonitor?.consumePendingClear() ?? false
        let batchPending = batchMemoryPressureMonitor?.consumePendingClear() ?? false
        if livePending || batchPending {
            Memory.clearCache()
        }
    }

    private func pace(_ performance: TranscriptionPerformance, after started: ContinuousClock.Instant,
                      collectC1: Bool = false) async throws {
        let memoryPressure = currentMemoryPressure()
        drainMemoryPressureCacheFlush()
        let began = collectC1 ? ProcessInfo.processInfo.systemUptime : nil
        defer { if let began { c1Diagnostics.paceSeconds += ProcessInfo.processInfo.systemUptime - began } }
        try await performance.pace(after: started, memoryPressure: memoryPressure)
    }

    private func paceClip(_ performance: TranscriptionPerformance, after started: ContinuousClock.Instant,
                          cachedDecode: Bool = false, collectC1: Bool = false) async throws {
        let memoryPressure = currentMemoryPressure()
        drainMemoryPressureCacheFlush()
        if cachedDecode && memoryPressure == .normal {
            await Task.yield()
            return
        }
        let began = collectC1 ? ProcessInfo.processInfo.systemUptime : nil
        defer { if let began { c1Diagnostics.paceSeconds += ProcessInfo.processInfo.systemUptime - began } }
        try await performance.paceClip(after: started, memoryPressure: memoryPressure)
    }

    private func measureRecognition<T>(_ kind: String, _ body: () throws -> T) rethrows -> T {
        defer { drainMemoryPressureCacheFlush() }
        guard performanceDiagnostics != nil else { return try body() }
        let began = ProcessInfo.processInfo.systemUptime
        defer {
            performanceDiagnostics?[kind + "Calls", default: 0] += 1
            performanceDiagnostics?[kind + "Seconds", default: 0] += ProcessInfo.processInfo.systemUptime - began
        }
        return try body()
    }

    private struct PerformanceInterval {
        let began: TimeInterval
        let accounted: TimeInterval
    }

    private func accountedRecognitionSeconds() -> TimeInterval {
        ["parakeet", "qwen", "giga", "parakeetLoad", "qwenLoad", "speakerLoad", "gigaLoad", "diarization",
         "contextPlan", "contextVocabulary", "contextPCM"]
            .reduce(SpeakerEmbeddingExtractor.inferenceMetrics.inferenceSeconds) {
                $0 + (performanceDiagnostics?[$1 + "Seconds"] ?? 0)
            }
    }

    private func beginPerformanceInterval() -> PerformanceInterval? {
        guard performanceDiagnostics != nil else { return nil }
        return PerformanceInterval(began: ProcessInfo.processInfo.systemUptime, accounted: accountedRecognitionSeconds())
    }

    private func endPerformanceInterval(_ interval: PerformanceInterval?, kind: String) {
        guard let interval else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - interval.began
        let accounted = accountedRecognitionSeconds() - interval.accounted
        performanceDiagnostics?[kind + "Calls", default: 0] += 1
        performanceDiagnostics?[kind + "Seconds", default: 0] += elapsed
        // Enclosing buckets overlap intentionally. Subtract only leaf inference,
        // load and embedding timers, never another enclosing phase's duration.
        performanceDiagnostics?[kind + "UnaccountedSeconds", default: 0] += max(0, elapsed - accounted)
    }

    private func acousticRecognition(_ samples: [Float], using russian: RussianSpeechRecognizer?,
                                     session: ParakeetRecognitionSession, caller: String = "") -> RecognitionAcousticResult? {
        guard !samples.isEmpty else { return nil }
        let key = AudioFingerprint(samples)
        if let cached = precomputedAcoustic[key] { return cached }
        guard let russian, samples.count <= 16_000 * 30 else { return nil }
        let decoderSamples = AudioClipNormalization.normalizeForRecognition(samples)
        let verifierResident = !session.keepPrimaryResident && session.isVerifierLoaded
        let releaseAfterMiss = session.memoryPolicy.isConstrained && session.isVerifierLoaded
        defer {
            if releaseAfterMiss {
                russian.releaseModel()
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        if releaseAfterMiss {
            Memory.clearCache()
        }
        guard verifierResident else {
            return measureRecognition("giga") { russian.recognizeDetailed(decoderSamples) }
        }
        performanceDiagnostics?["acousticCacheMissWhileVerifierLoaded", default: 0] += 1
        if batchRecognitionSession == ObjectIdentifier(session) {
            let label = caller.isEmpty ? "unknown" : caller
            c1Diagnostics.acousticMissCallers[label, default: 0] += 1
        }
        let result = measureRecognition("giga") { russian.recognizeDetailed(decoderSamples) }
        precomputedAcoustic[key] = .some(result)
        return result
    }

    private func verificationModel(_ session: ParakeetRecognitionSession,
                                   russian: RussianSpeechRecognizer? = nil) async throws -> Qwen3ASRModel {
        if session.memoryPolicy.isConstrained && !session.isVerifierLoaded {
            if let liveRussian {
                liveRussian.releaseModel()
                self.liveRussian = nil
            }
            if let russian, russian.isLoaded {
                russian.releaseModel()
            }
            malloc_zone_pressure_relief(nil, 0)
        }
        let beforeCount = session.verifierLoadCount, beforeSeconds = session.verifierLoadSeconds
        let beforeFailures = session.verifierLoadFailures
        defer {
            performanceDiagnostics?["qwenLoadCalls", default: 0] += Double(session.verifierLoadCount - beforeCount)
            performanceDiagnostics?["qwenLoadSeconds", default: 0] += session.verifierLoadSeconds - beforeSeconds
            performanceDiagnostics?["qwenLoadFailures", default: 0] += Double(session.verifierLoadFailures - beforeFailures)
        }
        return try await session.verifier()
    }

    private func verify(_ samples: [Float], with verifier: Qwen3ASRModel, session: ParakeetRecognitionSession,
                        acoustic russian: RussianSpeechRecognizer? = nil,
                        maxTokens: Int, context: String, language: String?,
                        c1IsCrop: Bool? = nil, c1CallReason: C1CallReason? = nil,
                        onCacheHit: () -> Void = {}) -> STTOutput {
        let result = session.verificationCache.valueWithHit(samples: samples, context: context, language: language, maxTokens: maxTokens,
            prepare: { Qwen3ASRReusableAudio(MLXArray(AudioClipNormalization.normalizeForRecognition(samples))) }, generate: { clip in
                let previousReuses = clip.reuseCount
                defer {
                    performanceDiagnostics?["qwenEncoderReuses", default: 0] += Double(clip.reuseCount - previousReuses)
                }
                return measureRecognition("qwen") {
                    let constrained = session.memoryPolicy.isConstrained
                    if constrained || (!session.keepPrimaryResident && samples.count >= 16_000 * 4),
                       let russian, russian.isLoaded {
                        russian.releaseModel()
                        malloc_zone_pressure_relief(nil, 0)
                        performanceDiagnostics?["acousticModelReleasedWhileVerifierLoaded", default: 0] += 1
                    }
                    if constrained && !session.keepPrimaryResident && samples.count >= 16_000 * 10 {
                        Memory.clearCache()
                    }
                    let began = c1IsCrop == nil ? nil : ProcessInfo.processInfo.systemUptime
                    let out = verifier.generate(reusing: clip, maxTokens: maxTokens, context: context, language: language,
                                                chunkDuration: 30, repetitionPenalty: 1.1)
                    if let c1IsCrop, let began {
                        recordC1QwenCall(sampleCount: samples.count, isCrop: c1IsCrop, reason: c1CallReason,
                                         seconds: ProcessInfo.processInfo.systemUptime - began)
                    }
                    if constrained {
                        Memory.clearCache()
                        drainMemoryPressureCacheFlush()
                    }
                    return out
                }
            }, completedTokens: { $0.segments?.count == 1 ? $0.generationTokens : nil })
        performanceDiagnostics?["qwenCacheHits", default: 0] += result.cacheHit ? 1 : 0
        if result.cacheHit {
            if c1IsCrop != nil { c1Diagnostics.qwenCacheHits += 1 }
            onCacheHit()
        }
        return result.output
    }

    private struct AudioFingerprint: Hashable {
        let count: Int
        let h1: UInt64
        let h2: UInt64

        var storageKey: String {
            "\(count):\(String(h1, radix: 16)):\(String(h2, radix: 16))"
        }

        init?(storageKey: String) {
            let parts = storageKey.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 3,
                  let count = Int(parts[0]),
                  let h1 = UInt64(parts[1], radix: 16),
                  let h2 = UInt64(parts[2], radix: 16) else { return nil }
            self.count = count
            self.h1 = h1
            self.h2 = h2
        }

        init(_ samples: [Float]) {
            self.count = samples.count
            var a: UInt64 = 14695981039346656037
            var b: UInt64 = 0x9e3779b97f4a7c15
            samples.withUnsafeBytes { raw in
                let byteCount = raw.count
                var offset = 0
                while offset + 8 <= byteCount {
                    var word: UInt64 = 0
                    withUnsafeMutableBytes(of: &word) { dst in
                        dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[offset..<(offset + 8)]))
                    }
                    a ^= word
                    a &*= 1099511628211
                    b = (b &+ word &+ 0x9e3779b97f4a7c15)
                    b = (b ^ (b >> 30)) &* 0xbf58476d1ce4e5b9
                    offset += 8
                }
                while offset < byteCount {
                    let byte = UInt64(raw[offset])
                    a ^= byte
                    a &*= 1099511628211
                    b ^= (byte << 8) &+ 0x517cc1b727220a95
                    b &*= 0x94d049bb133111eb
                    offset += 1
                }
            }
            self.h1 = a
            self.h2 = b
        }
    }

    private func cachedPrimary(_ samples: [Float]) -> String? {
        guard !samples.isEmpty else { return nil }
        return precomputedPrimary[AudioFingerprint(samples)]
    }

    private func primaryGenerate(_ samples: [Float], model: ParakeetRecognitionSession, caller: String = "") -> String {
        guard !samples.isEmpty else { return "" }
        let key = AudioFingerprint(samples)
        if let cached = precomputedPrimary[key] { return cached }
        if !model.keepPrimaryResident && model.isVerifierLoaded {
            if batchRecognitionSession == ObjectIdentifier(model) {
                c1Diagnostics.primaryCacheMissWhileVerifierLoaded += 1
            }
            performanceDiagnostics?["primaryCacheMissWhileVerifierLoaded", default: 0] += 1
            if !caller.isEmpty {
                performanceDiagnostics?["primaryCacheMiss_" + caller, default: 0] += 1
            }
        }
        let decoderSamples = AudioClipNormalization.normalizeForRecognition(samples)
        let text = measureRecognition("parakeet") { model.generate(decoderSamples).text }
        // A failed model load also yields an empty string, but is retryable.
        if model.isPrimaryLoaded { precomputedPrimary[key] = text }
        return text
    }

    private func precomputePrimary(_ samples: [Float], model: ParakeetRecognitionSession) {
        guard !samples.isEmpty else { return }
        let key = AudioFingerprint(samples)
        guard precomputedPrimary[key] == nil else { return }
        let decoderSamples = AudioClipNormalization.normalizeForRecognition(samples)
        precomputedPrimary[key] = measureRecognition("parakeet") { model.generate(decoderSamples).text }
    }

    /// Used by the local synthetic integration fixture to check session reuse.
    func liveModelIdentity() -> ObjectIdentifier? { liveModel?.loadedPrimaryIdentity }
    func liveRussianModelIdentity() -> ObjectIdentifier? { liveRussian.map(ObjectIdentifier.init) }
    func shortDecodeIsActive() -> Bool { activeShortDecodes > 0 }

    private func decodeShortMicrophone(_ model: ParakeetModel, samples: [Float]) async throws -> STTOutput {
        try Task.checkCancellation()
        let audio = MLXArray(AudioClipNormalization.normalizeForRecognition(samples))
        activeShortDecodes += 1
        let began = ProcessInfo.processInfo.systemUptime
        defer {
            activeShortDecodes -= 1
            performanceDiagnostics?["parakeetCalls", default: 0] += 1
            performanceDiagnostics?["parakeetSeconds", default: 0] += ProcessInfo.processInfo.systemUptime - began
        }
        // The short streaming API preserves a missing language as nil, rather
        // than substituting English. Drain it in an independent collector:
        // cancellation must not release MLX state while its producer still runs.
        let collector = Task<STTOutput, Error> {
            var final: STTOutput?
            for try await update in model.generateStream(audio: audio, generationParameters: ParakeetRecognitionSession.primaryParameters) {
                if case .result(let result) = update { final = result }
            }
            guard let final else { throw PisaError.message(L("Распознавание не вернуло результат")) }
            return final
        }
        let result = try await collector.value
        drainMemoryPressureCacheFlush()
        try Task.checkCancellation()
        return result
    }

    func finishLive() {
        liveMemoryPressureMonitor?.cancel()
        liveMemoryPressureMonitor = nil
        liveModel = nil; liveActivity = nil; liveVoices = nil; liveRussian = nil
        recentLanguageSegments = []
        pendingLiveLanguage.reset()
        Memory.clearCache()
        malloc_zone_pressure_relief(nil, 0)
        if let limit = previousLiveCacheLimit { Memory.cacheLimit = limit; previousLiveCacheLimit = nil }
    }

    func finalizeLiveMicrophone(
        segments: [TranscriptSegment],
        files: [(URL, Double)],
        modelDirectory: URL,
        context: String,
        learnedHints: [String: [String]] = [:],
        speakerDirectory: URL,
        verifierDirectory: URL? = nil,
        language: MeetingLanguage = .russian,
        performance: TranscriptionPerformance
    ) async -> [TranscriptSegment] {
        let useRussianPipeline = language == .russian
        let englishVocabulary = useRussianPipeline ? EnglishVocabulary("") : EnglishVocabulary(context, learnedHints: learnedHints)
        let micTargetIndices = segments.indices
            .filter { segments[$0].audioFile?.contains("-mic.") == true && segments[$0].embedding == nil }
            .sorted { segments[$0].start < segments[$1].start }
        guard !micTargetIndices.isEmpty else { return segments }

        let titanetURL = speakerDirectory.appendingPathComponent("titanet.onnx")
        guard FileManager.default.fileExists(atPath: titanetURL.path) else { return segments }

        guard let micEntry = files.first(where: { $0.0.lastPathComponent.contains("-mic.") && !$0.0.lastPathComponent.contains(".clean.") })
            ?? files.first(where: { $0.0.lastPathComponent.contains("-mic.") }),
              FileManager.default.fileExists(atPath: micEntry.0.path) else {
            return segments
        }

        var scratchDirectory: URL?
        var tempModel: ParakeetRecognitionSession?
        var fallbackVoices: SpeakerEngine?
        defer {
            fallbackVoices?.releaseDiarizer()
            tempModel?.releaseVerifier()
            tempModel?.releasePrimary()
            if let scratchDirectory {
                try? FileManager.default.removeItem(at: scratchDirectory)
            }
        }

        do {
            let micOffset = micEntry.1
            var analysisURL = micEntry.0
            if let remoteEntry = files.first(where: { !$0.0.lastPathComponent.contains("-mic.") }),
               FileManager.default.fileExists(atPath: remoteEntry.0.path) {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("pisa-live-mic-finalize-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                scratchDirectory = directory
                let remoteReader = try PreparedTrackReader(url: remoteEntry.0)
                analysisURL = try await AcousticEcho.clean(
                    microphone: micEntry.0,
                    offset: micOffset,
                    reference: remoteEntry.0,
                    referenceOffset: remoteEntry.1,
                    outputStart: micOffset,
                    outputDirectory: directory,
                    referenceReader: remoteReader
                ) { _, _ in }
            }

            let micReader = try PreparedTrackReader(url: analysisURL)
            let total = micReader.sampleCount
            guard total > 0 else { return segments }

            let sampleRate = PreparedTrackReader.sampleRate
            let sr = Int(sampleRate)
            var speechIntervals: [Range<Int>] = []
            speechIntervals.reserveCapacity(micTargetIndices.count)
            for segIdx in micTargetIndices {
                let seg = segments[segIdx]
                let lo = max(0, Int(((seg.start - micOffset) * sampleRate).rounded()) - sr)
                let hi = min(total, Int(((seg.end - micOffset) * sampleRate).rounded()) + sr)
                if hi > lo {
                    speechIntervals.append(lo..<hi)
                }
            }
            guard !speechIntervals.isEmpty else { return segments }

            let speechSpans = SpeechCoverage.joinNearby(speechIntervals, maximumGap: 15 * sr, maximumLength: .max)
            let windows = speechSpans.flatMap { span in
                SpeechChunking.remoteWindows(in: span, sampleRate: sr) { slice in
                    micReader.samples(at: Int64(slice.lowerBound), count: slice.count)
                }
            }
            guard !windows.isEmpty else { return segments }

            let embThreads = SpeakerEngine.batchThreadCount(
                for: performance.mode,
                isConstrainedMemory: performance.memoryPolicy.isConstrained
            )
            let extractor = try SpeakerEmbeddingExtractor(model: titanetURL, numThreads: embThreads)
            let embSampleRate = SpeakerEmbeddingExtractor.sampleRate
            let segURL = speakerDirectory.appendingPathComponent("segmentation.onnx")
            let directSegmenter = PyannoteSegmenter(modelURL: segURL, numThreads: 2)
            let voicesForDiarization: SpeakerEngine?
            if directSegmenter != nil {
                voicesForDiarization = nil
            } else if let existingVoices = liveVoices {
                voicesForDiarization = existingVoices
            } else if FileManager.default.fileExists(atPath: segURL.path) {
                let created = try SpeakerEngine(
                    directory: speakerDirectory,
                    numThreads: 2,
                    embeddingThreads: embThreads,
                    provider: "coreml"
                )
                fallbackVoices = created
                voicesForDiarization = created
            } else {
                voicesForDiarization = nil
            }

            var voiceRegions: [VoiceRegion] = []
            for window in windows {
                try Task.checkCancellation()
                let lower = max(0, min(total, window.lowerBound))
                let upper = max(lower, min(total, window.upperBound))
                guard upper > lower else { continue }
                let samples = micReader.samples(at: Int64(lower), count: upper - lower)
                guard !samples.isEmpty else { continue }
                let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)
                guard energy > 0.000001 else { continue }

                let rawRegions: [VoiceRegion]
                if let directSegmenter {
                    rawRegions = directSegmenter.regions(in: samples) ?? []
                } else if let voicesForDiarization {
                    rawRegions = voicesForDiarization.regions(samples, extractEmbeddings: false)
                } else {
                    rawRegions = []
                }

                let windowStartSeconds = micOffset + Double(lower) / sampleRate
                for region in rawRegions {
                    var embedding = region.embedding
                    var embeddingDuration = region.embeddingDuration
                    var mixed = region.speakerEvidenceIsMixed
                    if let embRange = region.embeddingRange {
                        let input = SpeakerEmbeddingInput(range: embRange, exclusions: region.embeddingExclusions)
                        mixed = input.hasSustainedOverlap(sampleCount: samples.count, sampleRate: embSampleRate)
                        if let excerpt = input.cleanRange(
                            sampleCount: samples.count,
                            minimumSamples: SpeakerEmbeddingExtractor.minimumSamples,
                            maximumSamples: embSampleRate * 8
                        ), let vector = extractor.vector(Array(samples[excerpt])) {
                            embedding = vector
                            embeddingDuration = Double(excerpt.count) / Double(embSampleRate)
                        }
                    }
                    voiceRegions.append(VoiceRegion(
                        start: windowStartSeconds + region.start,
                        end: windowStartSeconds + region.end,
                        embedding: embedding,
                        embeddingDuration: embeddingDuration,
                        speakerEvidenceIsMixed: mixed,
                        embeddingExclusions: region.embeddingExclusions
                    ))
                }
            }
            voiceRegions.sort { $0.start < $1.start }

            func extractDirectEmbedding(start: Double, end: Double) -> (vector: [Float], duration: Double)? {
                let sLo = max(0, Int(((start - micOffset) * sampleRate).rounded()))
                let sHi = min(total, Int(((end - micOffset) * sampleRate).rounded()))
                let available = sHi - sLo
                guard available >= SpeakerEmbeddingExtractor.minimumSamples else { return nil }
                let count = min(available, embSampleRate * 8)
                let excerpt = micReader.samples(at: Int64(sLo), count: count)
                guard let vector = extractor.vector(excerpt) else { return nil }
                return (vector, Double(excerpt.count) / Double(embSampleRate))
            }

            prepareVocabulary(context, learnedHints: learnedHints)

            let resolvedVerifier = ParakeetRecognitionPolicy.verifierDirectory(
                explicit: verifierDirectory,
                speakerDirectory: speakerDirectory
            )
            func resolveModel() -> ParakeetRecognitionSession? {
                if let existing = liveModel,
                   existing.primaryDirectory == modelDirectory.standardizedFileURL,
                   existing.verifierDirectory == resolvedVerifier.standardizedFileURL,
                   existing.memoryPolicy == performance.memoryPolicy {
                    return existing
                }
                if let tempModel { return tempModel }
                guard SpeechModelFiles.isUsable(at: modelDirectory, kind: .parakeet) else { return nil }
                tempModel = try? ParakeetRecognitionSession(
                    primaryDirectory: modelDirectory,
                    verifierDirectory: resolvedVerifier,
                    computeDType: .bfloat16,
                    keepPrimaryResident: false,
                    memoryPolicy: performance.memoryPolicy
                )
                return tempModel
            }

            var localActivity = liveActivity
            var attemptedActivityLoad = localActivity != nil
            func resolveActivity() -> SpeechDetector? {
                if let localActivity { return localActivity }
                guard !attemptedActivityLoad else { return nil }
                attemptedActivityLoad = true
                localActivity = try? SpeechDetector()
                return localActivity
            }

            let sortedMicIndices = segments.indices
                .filter { segments[$0].audioFile?.contains("-mic.") == true }
                .sorted {
                    segments[$0].start == segments[$1].start
                        ? segments[$0].end < segments[$1].end
                        : segments[$0].start < segments[$1].start
                }
            var micPositionBySegIdx: [Int: Int] = [:]
            micPositionBySegIdx.reserveCapacity(sortedMicIndices.count)
            var micPrefixMaxEnd: [Double] = []
            micPrefixMaxEnd.reserveCapacity(sortedMicIndices.count)
            var runningMaxEnd = -Double.infinity
            for (pos, idx) in sortedMicIndices.enumerated() {
                micPositionBySegIdx[idx] = pos
                runningMaxEnd = max(runningMaxEnd, segments[idx].end)
                micPrefixMaxEnd.append(runningMaxEnd)
            }

            var updated = segments
            var replacements: [Int: [TranscriptSegment]] = [:]
            var regionCursor = 0

            for segIdx in micTargetIndices {
                try Task.checkCancellation()
                let seg = segments[segIdx]
                while regionCursor < voiceRegions.count && voiceRegions[regionCursor].end <= seg.start {
                    regionCursor += 1
                }
                var overlapping: [VoiceRegion] = []
                var scan = regionCursor
                while scan < voiceRegions.count && voiceRegions[scan].start < seg.end {
                    if voiceRegions[scan].end > seg.start {
                        overlapping.append(voiceRegions[scan])
                    }
                    scan += 1
                }

                let significantWithEmbeddings = overlapping.filter { region in
                    let overlap = min(seg.end, region.end) - max(seg.start, region.start)
                    return overlap >= 1.0 && region.embedding != nil
                }
                var hasSpeakerChange = false
                if significantWithEmbeddings.count >= 2 {
                    outer: for i in 0..<(significantWithEmbeddings.count - 1) {
                        guard let embA = significantWithEmbeddings[i].embedding else { continue }
                        for j in (i + 1)..<significantWithEmbeddings.count {
                            guard significantWithEmbeddings[i].end <= significantWithEmbeddings[j].start + 0.05,
                                  let embB = significantWithEmbeddings[j].embedding else { continue }
                            if VoiceMatcher.similarity(embA, embB) < 0.72 {
                                hasSpeakerChange = true
                                break outer
                            }
                        }
                    }
                }

                if !hasSpeakerChange {
                    if let dominant = overlapping.max(by: {
                        (min(seg.end, $0.end) - max(seg.start, $0.start))
                            < (min(seg.end, $1.end) - max(seg.start, $1.start))
                    }) {
                        updated[segIdx].embedding = dominant.embedding
                        updated[segIdx].embeddingDuration = dominant.embeddingDuration
                        updated[segIdx].speakerEvidenceIsMixed = dominant.speakerEvidenceIsMixed
                        if dominant.embedding == nil,
                           dominant.speakerEvidenceIsMixed != true,
                           dominant.embeddingExclusions.isEmpty,
                           seg.end - seg.start >= 1.5,
                           let direct = extractDirectEmbedding(start: seg.start, end: seg.end) {
                            updated[segIdx].embedding = direct.vector
                            updated[segIdx].embeddingDuration = direct.duration
                        }
                    } else if seg.end - seg.start >= 1.5,
                              let direct = extractDirectEmbedding(start: seg.start, end: seg.end) {
                        updated[segIdx].embedding = direct.vector
                        updated[segIdx].embeddingDuration = direct.duration
                    }
                } else {
                    var subregions = overlapping.compactMap { region -> VoiceRegion? in
                        let subStart = max(seg.start, region.start)
                        let subEnd = min(seg.end, region.end)
                        guard subEnd - subStart >= 0.2 else { return nil }
                        var clipped = region
                        clipped.start = subStart
                        clipped.end = subEnd
                        return clipped
                    }
                    guard subregions.count >= 2, let activeModel = resolveModel() else {
                        updated[segIdx].speakerEvidenceIsMixed = true
                        continue
                    }

                    let segLo = max(0, Int(((seg.start - micOffset) * sampleRate).rounded()))
                    let segHi = min(total, Int(((seg.end - micOffset) * sampleRate).rounded()))
                    if segHi > segLo, let activity = resolveActivity() {
                        let segSamples = micReader.samples(at: Int64(segLo), count: segHi - segLo)
                        let segSampleCount = segSamples.count
                        let segOrigin = micOffset + Double(segLo) / sampleRate
                        let vadSpeech = activity.regions(segSamples).map { region in
                            Int((region.start * sampleRate).rounded())..<Int((region.end * sampleRate).rounded())
                        }
                        let covered = subregions.map { sub in
                            Int(((sub.start - segOrigin) * sampleRate).rounded())..<Int(((sub.end - segOrigin) * sampleRate).rounded())
                        }
                        let uncovered = SpeechCoverage.uncovered(
                            speech: vadSpeech,
                            covered: covered,
                            sampleCount: segSampleCount,
                            minimumPartialLength: 4800
                        )
                        let minimumUncoveredSamples = Int(0.2 * sampleRate)
                        var addedUncovered = false
                        for gap in uncovered where gap.count >= minimumUncoveredSamples {
                            subregions.append(VoiceRegion(
                                start: segOrigin + Double(gap.lowerBound) / sampleRate,
                                end: segOrigin + Double(gap.upperBound) / sampleRate,
                                embedding: nil,
                                speakerEvidenceIsMixed: nil,
                                recoveredSpeech: true
                            ))
                            addedUncovered = true
                        }
                        if addedUncovered {
                            subregions.sort { $0.start < $1.start }
                        }
                    }

                    let micPos = micPositionBySegIdx[segIdx]
                    let prevMicSample = micPos.flatMap { pos -> Int? in
                        guard pos > 0 else { return nil }
                        return max(0, Int(((micPrefixMaxEnd[pos - 1] - micOffset) * sampleRate).rounded()))
                    } ?? 0
                    let nextMicSample = micPos.flatMap { pos -> Int? in
                        guard pos + 1 < sortedMicIndices.count else { return nil }
                        return min(total, Int(((segments[sortedMicIndices[pos + 1]].start - micOffset) * sampleRate).rounded()))
                    } ?? total

                    var newSegments: [TranscriptSegment] = []
                    newSegments.reserveCapacity(subregions.count)
                    var splitSucceeded = true
                    for (subIdx, sub) in subregions.enumerated() {
                        let prevEnd = subIdx > 0 ? subregions[subIdx - 1].end : max(micOffset, seg.start - 0.25)
                        let nextStart = subIdx + 1 < subregions.count ? subregions[subIdx + 1].start : min(micOffset + Double(total) / sampleRate, seg.end + 0.25)
                        let leadDivisor = subIdx == 0 ? 1.0 : 2.0
                        let trailDivisor = subIdx == subregions.count - 1 ? 1.0 : 2.0
                        let leading = min(0.25, max(0, (sub.start - prevEnd) / leadDivisor))
                        let trailing = min(0.25, max(0, (nextStart - sub.end) / trailDivisor))
                        let sLo = max(0, Int(((sub.start - leading - micOffset) * sampleRate).rounded()))
                        let sHi = min(total, Int(((sub.end + trailing - micOffset) * sampleRate).rounded()))
                        guard sHi > sLo else {
                            splitSucceeded = false
                            break
                        }
                        let subSamples = micReader.samples(at: Int64(sLo), count: sHi - sLo)
                        let subDuration = sub.end - sub.start
                        let speechStart = max(0, sub.start - micOffset - Double(sLo) / sampleRate)
                        let expandedSamples: [Float]?
                        if subDuration < 2.0 {
                            let bounds = max(0, Int(((sub.start - micOffset) * sampleRate).rounded()))..<min(total, Int(((sub.end - micOffset) * sampleRate).rounded()))
                            let expPrev = subIdx > 0
                                ? max(prevMicSample, max(0, Int(((subregions[subIdx - 1].end - micOffset) * sampleRate).rounded())))
                                : prevMicSample
                            let expNext = subIdx + 1 < subregions.count
                                ? min(nextMicSample, min(total, Int(((subregions[subIdx + 1].start - micOffset) * sampleRate).rounded())))
                                : nextMicSample
                            if let expanded = SpeechCoverage.safeExpansion(
                                region: bounds,
                                base: sLo..<sHi,
                                previousEnd: expPrev,
                                nextStart: expNext,
                                sampleCount: total,
                                maximumPadding: 8000
                            ) {
                                expandedSamples = micReader.samples(at: Int64(expanded.lowerBound), count: expanded.count)
                            } else {
                                expandedSamples = nil
                            }
                        } else {
                            expandedSamples = nil
                        }

                        guard let recognized = try? await recognize(
                            subSamples,
                            speechStart: speechStart,
                            expandedSamples: expandedSamples,
                            model: activeModel,
                            russian: useRussianPipeline ? liveRussian : nil,
                            vocabulary: context,
                            language: language,
                            englishVocabulary: englishVocabulary,
                            duration: subDuration,
                            isMic: true,
                            performance: performance
                        ) else {
                            try Task.checkCancellation()
                            splitSucceeded = false
                            break
                        }
                        let rawText = useRussianPipeline
                            ? (recognized.russianLexical ?? recognized.russianBackchannel ?? recognized.text)
                            : recognized.text
                        let normalizedText = (useRussianPipeline
                            ? TranscriptOrthography.normalize(rawText, vocabulary: context)
                            : EnglishRecognition.normalize(rawText, vocabulary: englishVocabulary))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if normalizedText.isEmpty {
                            if sub.recoveredSpeech { continue }
                            splitSucceeded = false
                            break
                        }
                        var subSegment = TranscriptSegment(
                            start: sub.start,
                            end: sub.end,
                            speaker: seg.speaker,
                            text: normalizedText
                        )
                        subSegment.independentRecognitionLanguage = recognized.independentLanguage
                        subSegment.audioFile = seg.audioFile
                        if sub.embedding != nil {
                            subSegment.embedding = sub.embedding
                            subSegment.embeddingDuration = sub.embeddingDuration
                        } else if sub.speakerEvidenceIsMixed != true,
                                  sub.embeddingExclusions.isEmpty,
                                  subDuration >= 1.5,
                                  let direct = extractDirectEmbedding(start: sub.start, end: sub.end) {
                            subSegment.embedding = direct.vector
                            subSegment.embeddingDuration = direct.duration
                        }
                        subSegment.speakerEvidenceIsMixed = sub.speakerEvidenceIsMixed
                        newSegments.append(subSegment)
                    }

                    if splitSucceeded && !newSegments.isEmpty {
                        replacements[segIdx] = newSegments
                    } else {
                        updated[segIdx].speakerEvidenceIsMixed = true
                    }
                }
            }

            if replacements.isEmpty {
                return RecognitionOverlapFilter.filter(updated)
            }
            var result: [TranscriptSegment] = []
            result.reserveCapacity(updated.count + replacements.count)
            for idx in updated.indices {
                if let split = replacements[idx] {
                    result.append(contentsOf: split)
                } else {
                    result.append(updated[idx])
                }
            }
            return RecognitionOverlapFilter.filter(result)
        } catch {
            if error is CancellationError { return segments }
            Self.transcriptionLog.error("Live microphone finalization skipped: \(error.localizedDescription, privacy: .public)")
            return segments
        }
    }

    func commitLiveWindow(through committedEnd: Double) -> BatchTranscriptionCheckpoint.FirstPass? {
        recentLanguageSegments.removeAll { $0.end > committedEnd + 0.01 }
        pendingLiveLanguage.prune(after: committedEnd, olderThan: committedEnd - 120)
        return pendingLiveLanguage.snapshot()
    }

    func transcribe(files: [(URL, Double)], modelDirectory: URL, context: String,
                    learnedHints: [String: [String]] = [:],
                    speakerDirectory: URL, verifierDirectory: URL? = nil, profiles: [VoiceProfile]? = nil,
                    language: MeetingLanguage = .russian, quiet: Bool = true,
                    performance: TranscriptionPerformance? = nil, live: Bool = false, russianVerification: Bool = true,
                    contextualVerification: Bool = true, preceding: [TranscriptSegment] = [], collectDiagnostics: Bool = false,
                    retainProcessedMicrophone: Bool = true, checkpointURL: URL? = nil,
                    progressUpdate: (@Sendable (TranscriptionProgressUpdate) async -> Void)? = nil,
                    progress: @escaping @Sendable (Double, String) async -> Void) async throws -> [TranscriptSegment] {
        try await transcribeAudio(files: files, modelDirectory: modelDirectory, context: context, learnedHints: learnedHints,
            speakerDirectory: speakerDirectory, verifierDirectory: verifierDirectory,
            profiles: profiles, language: language, performance: performance ?? TranscriptionPerformance(mode: quiet ? .quiet : .normal, memoryPolicy: defaultMemoryPolicy), live: live,
            russianVerification: russianVerification, contextualVerification: contextualVerification, preceding: preceding,
            collectDiagnostics: collectDiagnostics, retainProcessedMicrophone: retainProcessedMicrophone, checkpointURL: checkpointURL,
            progressUpdate: progressUpdate, progress: progress).segments
    }

    func transcribeWindow(files: [(URL, Double)], echoHistory: [CaptureWindowFile] = [],
                          modelDirectory: URL, context: String, learnedHints: [String: [String]] = [:],
                          speakerDirectory: URL, verifierDirectory: URL? = nil,
                          language: MeetingLanguage = .russian,
                          performance: TranscriptionPerformance, preceding: [TranscriptSegment],
                          boundaryCheck: WindowBoundaryCheck?,
                          progressUpdate: (@Sendable (TranscriptionProgressUpdate) async -> Void)? = nil,
                          progress: @escaping @Sendable (Double, String) async -> Void = { _, _ in }) async throws -> WindowPass {
        try await transcribeAudio(files: files, modelDirectory: modelDirectory, context: context, learnedHints: learnedHints,
            speakerDirectory: speakerDirectory, verifierDirectory: verifierDirectory,
            language: language, performance: performance, live: true, preceding: preceding, echoHistory: echoHistory, boundaryCheck: boundaryCheck,
            progressUpdate: progressUpdate, progress: progress)
    }

    private func transcribeAudio(files: [(URL, Double)], modelDirectory: URL, context: String,
                                 learnedHints: [String: [String]] = [:],
                                 speakerDirectory: URL, verifierDirectory: URL? = nil,
                                 profiles: [VoiceProfile]? = nil, language: MeetingLanguage = .russian,
                                 performance: TranscriptionPerformance, live: Bool,
                                 russianVerification: Bool = true, contextualVerification: Bool = true,
                                 preceding: [TranscriptSegment], collectDiagnostics: Bool = false, echoHistory: [CaptureWindowFile] = [],
                                 boundaryCheck: WindowBoundaryCheck? = nil, retainProcessedMicrophone: Bool = false, checkpointURL: URL? = nil,
                                 progressUpdate: (@Sendable (TranscriptionProgressUpdate) async -> Void)? = nil,
                                 progress: @escaping @Sendable (Double, String) async -> Void) async throws -> WindowPass {
        let useRussianPipeline = language == .russian
        contextDiagnostics = []
        if !live { c1Diagnostics = C1Diagnostics() }
        defer {
            if !live {
                batchRecognitionSession = nil
                recordC1Aggregate(.batchEnd)
            }
        }
        guard SpeechModelFiles.isUsable(at: modelDirectory, kind: .parakeet) else { throw PisaError.message(L("Выберите папку модели Parakeet с config.json и model.safetensors")) }
        let verifierDirectory = ParakeetRecognitionPolicy.verifierDirectory(explicit: verifierDirectory, speakerDirectory: speakerDirectory)
        // Checkpoint stamps also need custom-folder access before the lazy model
        // session is created. Its own grant survives across live windows.
        let verifierAccess = verifierDirectory.startAccessingSecurityScopedResource()
        defer { if verifierAccess { verifierDirectory.stopAccessingSecurityScopedResource() } }
        let memoryPolicy = performance.memoryPolicy
        let pressureMonitor: MemoryPressureMonitor?
        let previousBatchPressureMonitor = batchMemoryPressureMonitor
        if live {
            if liveMemoryPressureMonitor == nil {
                liveMemoryPressureMonitor = MemoryPressureMonitor()
            }
            pressureMonitor = nil
        } else {
            let monitor = MemoryPressureMonitor()
            batchMemoryPressureMonitor = monitor
            pressureMonitor = monitor
        }
        defer {
            if let pressureMonitor {
                pressureMonitor.cancel()
                batchMemoryPressureMonitor = previousBatchPressureMonitor
            }
        }
        let previousCacheLimit = Memory.cacheLimit
        if live && previousLiveCacheLimit == nil { previousLiveCacheLimit = previousCacheLimit }
        Memory.cacheLimit = memoryPolicy.mlxSessionCacheLimitBytes
        defer {
            if !live {
                Memory.clearCache()
                malloc_zone_pressure_relief(nil, 0)
                Memory.cacheLimit = previousCacheLimit
            }
        }
        let recognitionVocabulary = SpokenVocabulary.mergingSpeakerNames(
            vocabulary: context, speakerNames: profiles?.map(\.name) ?? [])
        let englishVocabulary = useRussianPipeline
            ? EnglishVocabulary("")
            : EnglishVocabulary(recognitionVocabulary, learnedHints: learnedHints)
        let checkpoint: BatchTranscriptionCheckpoint?
        if let checkpointURL {
            let russianDirectory = speakerDirectory.deletingLastPathComponent()
                .appendingPathComponent(RussianSpeechRecognizer.directoryName)
            let russianFiles = useRussianPipeline
                ? ["encoder.int8.onnx", "decoder.onnx", "joiner.onnx", "tokens.txt"]
                    .map { russianDirectory.appendingPathComponent($0) }
                : []
            let speakerFiles = ["titanet.onnx", "segmentation.onnx"].map { speakerDirectory.appendingPathComponent($0) }
            let bundledModels = [Bundle.main.url(forResource: "silero_vad", withExtension: "onnx")].compactMap { $0 }
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            var checkpointVariants = ParakeetRecognitionPolicy.checkpointVariants
            if !useRussianPipeline {
                checkpointVariants["__meeting_language"] = [language.rawValue]
            }
            let inputs = try BatchTranscriptionCheckpoint.Inputs(files: files, model: modelDirectory,
                vocabulary: recognitionVocabulary, variants: checkpointVariants, build: build,
                supportingModels: speakerFiles + russianFiles + bundledModels + ParakeetRecognitionPolicy.verifierCheckpointFiles(directory: verifierDirectory, speakerDirectory: speakerDirectory))
            let saved = try await ProtectedFileRead.waitForAccess(read: {
                try BatchTranscriptionCheckpoint.load(from: checkpointURL)
            }, onDenied: {})
            if let saved, !Set(saved.inputs.tracks.map(\.name)).isSubset(of: Set(inputs.tracks.map(\.name))) {
                throw PisaError.message(L("Одна из аудиодорожек встречи недоступна"))
            }
            if let saved, saved.inputs == inputs { checkpoint = saved }
            else {
                checkpoint = BatchTranscriptionCheckpoint(inputs: inputs)
                try await ProtectedFileRead.waitForAccess(read: {
                    try checkpoint?.save(to: checkpointURL)
                }, onDenied: {})
            }
        } else { checkpoint = nil }
        let firstPass = checkpoint?.recognition ?? BatchTranscriptionCheckpoint.FirstPass()
        var committedSegmentCount = firstPass.segments.count
        defer {
            if Task.isCancelled, let checkpoint, let checkpointURL {
                checkpoint.trimUncommittedSegments(after: committedSegmentCount)
                try? checkpoint.save(to: checkpointURL)
            }
        }
        let resumeProgress = min(checkpoint?.progress ?? 0, 0.99)
        let reportedProgress = Mutex(resumeProgress)
        let lastSyncReportAt = Mutex<TimeInterval>(0)
        let progressClosed = Mutex(false)
        defer { progressClosed.withLock { $0 = true } }
        // A restarted process still needs its models and any transient audio preparation.
        // Keep the saved fraction visible during that work and never move backward.
        let reportUpdate: @Sendable (Double, Double?, String, Bool) async -> Void = { fraction, ceiling, description, allowsCreep in
            guard !progressClosed.withLock({ $0 }) else { return }
            let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
            let effective = reportedProgress.withLock { highest -> Double in
                let next = max(highest, clamped)
                highest = next
                return next
            }
            let effectiveCeiling = ceiling.map { max(effective, $0.isFinite ? min(max($0, 0), 1) : effective) }
            await progress(effective, description)
            if let progressUpdate {
                await progressUpdate(TranscriptionProgressUpdate(
                    fraction: effective, ceiling: effectiveCeiling, phase: description, allowsCreep: allowsCreep
                ))
            }
        }
        let reportFromSync: @Sendable (Double, Double?, String) -> Void = { fraction, ceiling, description in
            guard !progressClosed.withLock({ $0 }) else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let shouldEmit = lastSyncReportAt.withLock { last -> Bool in
                if now - last < 0.15 { return false }
                last = now
                return true
            }
            guard shouldEmit else { return }
            Task {
                await reportUpdate(fraction, ceiling, description, true)
            }
        }
        prepareVocabulary(recognitionVocabulary, learnedHints: learnedHints)
        var generated: URL?
        var sourceMicrophone: URL?
        var scratch: URL?
        var keepGenerated = false
        defer {
            trackReaders.removeAll()
            precomputedPrimary.removeAll()
            precomputedAcoustic.removeAll()
            if let scratch { try? FileManager.default.removeItem(at: scratch) }
            else if !keepGenerated, let generated { try? FileManager.default.removeItem(at: generated) }
        }
        var preparedFiles = files.filter { !$0.0.lastPathComponent.contains(".clean.") }
        let hasEchoCancellation = preparedFiles.contains { $0.0.lastPathComponent.contains("-mic.") }
            && preparedFiles.contains { $0.0.lastPathComponent.contains("-remote.") }
        let progressScale = BatchProgressScale(hasEchoCancellation: hasEchoCancellation,
                                               contextualVerification: contextualVerification)
        if let mic = preparedFiles.first(where: { $0.0.lastPathComponent.contains("-mic.") }),
           let remote = preparedFiles.first(where: { $0.0.lastPathComponent.contains("-remote.") }) {
            await reportUpdate(progressScale.echoRange.lowerBound, progressScale.echoRange.upperBound,
                               L("Подготавливаю подавление эха"), true)
            if !retainProcessedMicrophone || checkpointURL != nil {
                let directory = checkpointURL?.appendingPathExtension("audio")
                    ?? FileManager.default.temporaryDirectory.appendingPathComponent("pisa-transcription-" + UUID().uuidString)
                if FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                scratch = directory
            }
            let micHistory = echoHistory.first { $0.url.lastPathComponent.contains("-mic.") }
            let remoteHistory = echoHistory.first { $0.url.lastPathComponent.contains("-remote.") }
            let micOffset = micHistory?.offset ?? mic.1
            let remoteReader = (!live && remoteHistory == nil) ? try trackReader(for: remote.0) : nil
            let clean = try await AcousticEcho.clean(microphone: micHistory?.url ?? mic.0, offset: micOffset,
                reference: remoteHistory?.url ?? remote.0, referenceOffset: remoteHistory?.offset ?? remote.1,
                outputStart: mic.1, outputDirectory: scratch, referenceReader: remoteReader) { fraction, phase in
                let mapped = progressScale.interpolate(progressScale.echoRange, unit: fraction)
                let ceiling = progressScale.ceiling(from: mapped, stepEnd: mapped + 0.01, stageRange: progressScale.echoRange)
                await reportUpdate(mapped, ceiling, phase, true)
            }
            generated = clean
            if let previous = checkpoint?.processedMicrophone {
                for index in firstPass.segments.indices where firstPass.segments[index].audioFile == previous {
                    firstPass.segments[index].audioFile = clean.lastPathComponent
                }
            }
            checkpoint?.processedMicrophone = clean.lastPathComponent
            sourceMicrophone = mic.0
            let cleanOffset = micOffset + Double(AcousticEcho.outputStartFrame(offset: micOffset, start: mic.1)) / 16_000
            preparedFiles = preparedFiles.map { $0.0 == mic.0 ? (clean, cleanOffset) : $0 }
        }
        let sortedFiles = preparedFiles.sorted(by: { !$0.0.lastPathComponent.contains("-mic.") && $1.0.lastPathComponent.contains("-mic.") })
        let russianDirectory = speakerDirectory.deletingLastPathComponent().appendingPathComponent(RussianSpeechRecognizer.directoryName)

        let model: ParakeetRecognitionSession
        let russian: RussianSpeechRecognizer?
        let firstPassTiming = beginPerformanceInterval()
        var firstPassTimingFinished = false
        defer { if !firstPassTimingFinished { endPerformanceInterval(firstPassTiming, kind: "firstPassTotal") } }

        if live {
            await reportUpdate(progressScale.modelLoadRange.lowerBound, progressScale.modelLoadRange.upperBound,
                               L("Загружаю модель в память"), true)
            let activity: SpeechDetector
            if let existing = liveActivity { activity = existing } else { activity = try SpeechDetector(); liveActivity = activity }
            if let existing = liveModel,
               existing.primaryDirectory == modelDirectory.standardizedFileURL,
               existing.verifierDirectory == verifierDirectory.standardizedFileURL,
               existing.memoryPolicy == memoryPolicy {
                model = existing
            } else {
                model = try measureRecognition("parakeetLoad") {
                    try ParakeetRecognitionSession(primaryDirectory: modelDirectory, verifierDirectory: verifierDirectory,
                                                   computeDType: .bfloat16,
                                                   keepPrimaryResident: memoryPolicy.keepPrimaryModelResidentInLive,
                                                   memoryPolicy: memoryPolicy)
                }
                liveModel = model
            }
            var voices: SpeakerEngine?
            if let existing = liveVoices { voices = existing }
            else if FileManager.default.fileExists(atPath: speakerDirectory.appendingPathComponent("titanet.onnx").path) {
                voices = try measureRecognition("speakerLoad") {
                    try SpeakerEngine(directory: speakerDirectory, numThreads: 2, preferDirectSegmentation: true)
                }
                liveVoices = voices
            } else {
                voices = nil
            }
            if !russianVerification || !useRussianPipeline { russian = nil }
            else if let existing = liveRussian { russian = existing }
            else {
                russian = try? measureRecognition("gigaLoad") {
                    try RussianSpeechRecognizer(directory: russianDirectory, numThreads: 2)
                }
                liveRussian = russian
            }
            let recognitionStart = progressScale.recognitionRange.lowerBound
            await reportUpdate(recognitionStart,
                               progressScale.ceiling(from: recognitionStart, stepEnd: recognitionStart,
                                                     stageRange: progressScale.recognitionRange),
                               L("Определяю речь и голоса"), true)
            var startedRecognition = false
            for (fileIndex, item) in sortedFiles.enumerated() {
                try Task.checkCancellation()
                let (url, offset) = item
                let track = (url == generated ? sourceMicrophone : nil)?.lastPathComponent ?? url.lastPathComponent
                if checkpoint?.firstPassComplete == true { break }
                if checkpoint?.completedTracks.contains(track) == true { continue }
                let reader = try trackReader(for: url)
                let total = reader.sampleCount
                let isMic = url.lastPathComponent.contains("-mic.")
                let ranges: [VoiceRegion]
                if isMic {
                    let detected = try activity.regions(in: reader).map {
                        Int(($0.start * 16000).rounded())..<Int(($0.end * 16000).rounded())
                    }
                    ranges = SpeechCoverage.joinNearby(detected, maximumGap: 12_800, maximumLength: 960_000,
                        shortTurnLength: 48_000, maximumShortTurnGap: 4_000).map {
                        VoiceRegion(start: Double($0.lowerBound) / 16000, end: Double($0.upperBound) / 16000, embedding: nil)
                    }
                }
                else {
                    let sr = PreparedTrackReader.sampleRate
                    let windows = SpeechChunking.remoteWindows(totalSamples: total, sampleRate: Int(sr)) { slice in
                        reader.samples(at: Int64(slice.lowerBound), count: slice.count)
                    }
                    ranges = windows.map {
                        VoiceRegion(start: Double($0.lowerBound) / sr, end: Double($0.upperBound) / sr, embedding: nil)
                    }
                }
                let completed = checkpoint?.rangesCompleted[track] ?? 0
                for (rangeIndex, range) in ranges.enumerated().dropFirst(completed) {
                    try Task.checkCancellation()
                    let sampleRate = PreparedTrackReader.sampleRate
                    let lower = max(0, min(total, Int(range.start * sampleRate)))
                    let upper = max(lower, min(total, Int(ceil(range.end * sampleRate))))
                    guard upper > lower else { continue }
                    let original = lower..<upper
                    let padding = Int(0.25 * sampleRate)
                    let readRange: Range<Int>
                    if isMic {
                        let previousEnd = rangeIndex > 0
                            ? Int(ceil(ranges[..<rangeIndex].map(\.end).max()! * sampleRate)) : lower - 2 * padding
                        let nextStart = rangeIndex + 1 < ranges.count
                            ? Int(ranges[rangeIndex + 1].start * sampleRate) : upper + 2 * padding
                        readRange = SpeechCoverage.safeExpansion(region: original, base: original, previousEnd: previousEnd,
                            nextStart: nextStart, sampleCount: total, maximumPadding: padding) ?? original
                    } else { readRange = original }
                    var position = readRange.lowerBound
                    let samples = reader.samples(at: Int64(readRange.lowerBound), count: readRange.count)
                    let start = Double(readRange.lowerBound) / sampleRate
                    let duration = Double(samples.count) / sampleRate
                    if !samples.isEmpty {
                        let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)
                        if energy > 0.000001 {
                            var regions = isMic
                                ? [VoiceRegion(start: max(0, range.start - start), end: min(duration, range.end - start), embedding: nil)]
                                : voices.map { voices in
                                    measureRecognition("diarization") { voices.regions(samples, extractEmbeddings: false) }
                                } ?? []
                            var protectedShortSpeech: [Range<Int>] = []
                            if !isMic {
                                func sampleRange(_ region: VoiceRegion) -> Range<Int> {
                                    Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                }
                                let speech = activity.regions(samples).map(sampleRange)
                                let covered = regions.enumerated().map { index, region in
                                    let previous = regions[..<index].map(\.end).max() ?? 0
                                    let next = index + 1 < regions.count ? regions[index + 1].start : duration
                                    let leading = min(0.25, max(0, (region.start - previous) / 2))
                                    let trailing = min(0.25, max(0, (next - region.end) / 2))
                                    return Int((region.start - leading) * 16000)..<min(samples.count, Int((region.end + trailing) * 16000))
                                }
                                let missing = SpeechCoverage.uncovered(speech: speech,
                                    covered: covered, sampleCount: samples.count,
                                    minimumPartialLength: 4800)
                                protectedShortSpeech = SpeechCoverage.shortSpeechHiddenByPadding(speech: speech,
                                    diarized: regions.map(sampleRange), padded: covered, sampleCount: samples.count,
                                    maximumLength: 8000, minimumPartialLength: 4800) { turn in
                                        !activity.regions(Array(samples[turn])).isEmpty
                                    }
                                regions += missing.flatMap { gap in
                                    voices?.recoveredRegions(samples, in: gap) ?? [VoiceRegion(
                                        start: Double(gap.lowerBound) / 16000, end: Double(gap.upperBound) / 16000,
                                        embedding: nil, recoveredSpeech: true)]
                                }
                                regions += protectedShortSpeech.map { turn in
                                    VoiceRegion(start: Double(turn.lowerBound) / 16000, end: Double(turn.upperBound) / 16000,
                                        embedding: nil, recoveredSpeech: true, recoveryRange: turn)
                                }
                                regions.sort { $0.start < $1.start }
                            }
                            regions = regions.flatMap { region -> [VoiceRegion] in
                                let lower = max(0, Int(region.start * 16000))
                                let upper = min(samples.count, Int(region.end * 16000))
                                guard upper > lower else { return [] }
                                if region.recoveredSpeech, upper - lower <= 24 * 16_000 + 1 { return [region] }
                                let chunks = SpeechChunking.ranges(in: samples, range: lower..<upper)
                                return chunks.map { chunk in
                                    let input = SpeakerEmbeddingInput.forChunk(chunk, chunkCount: chunks.count,
                                        originalRange: region.embeddingRange, exclusions: region.embeddingExclusions,
                                        isMicrophone: isMic, recoveredSpeech: region.recoveredSpeech)
                                    return VoiceRegion(start: Double(chunk.lowerBound) / 16000, end: Double(chunk.upperBound) / 16000,
                                        embedding: nil, recoveredSpeech: region.recoveredSpeech,
                                        embeddingExclusions: input?.exclusions ?? [], embeddingRange: input?.range)
                                }
                            }
                            struct LiveRegionItem {
                                let region: VoiceRegion
                                let lower: Int
                                let upper: Int
                                let regionSamples: [Float]
                                let speech: Range<Double>
                                let speechStart: Double
                                let duration: Double
                                let expandedSamples: [Float]?
                            }
                            var liveItems: [LiveRegionItem] = []
                            liveItems.reserveCapacity(regions.count)
                            for (index, region) in regions.enumerated() {
                                try Task.checkCancellation()
                                let previous = regions[..<index].filter { !$0.recoveredSpeech }.map(\.end).max() ?? 0
                                let next = regions.dropFirst(index + 1).first { !$0.recoveredSpeech }?.start ?? duration
                                let leadingDivisor = isMic && index == 0 ? 1.0 : 2.0
                                let trailingDivisor = isMic && index == regions.count - 1 ? 1.0 : 2.0
                                let leading = region.recoveredSpeech ? 0 : min(0.25, max(0, (region.start - previous) / leadingDivisor))
                                let trailing = region.recoveredSpeech ? 0 : min(0.25, max(0, (next - region.end) / trailingDivisor))
                                var lower = max(0, Int((region.start - leading) * 16000))
                                var upper = min(samples.count, Int((region.end + trailing) * 16000))
                                if let gap = region.recoveryRange {
                                    let evidence = Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                    let context = SpeakerRecovery.recognitionRange(for: evidence, in: gap, padding: 1920)
                                    lower = max(0, context.lowerBound)
                                    upper = min(samples.count, context.upperBound)
                                }
                                guard upper > lower else { continue }
                                if !region.recoveredSpeech, !protectedShortSpeech.isEmpty {
                                    let evidence = Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                    let trimmed = SpeechCoverage.trimPadding(lower..<upper, around: evidence, avoiding: protectedShortSpeech)
                                    lower = trimmed.lowerBound
                                    upper = trimmed.upperBound
                                }
                                let regionSamples = Array(samples[lower..<upper])
                                if region.recoveredSpeech {
                                    let evidenceLower = max(0, Int((region.start * 16000).rounded()))
                                    let evidenceUpper = min(samples.count, Int((region.end * 16000).rounded()))
                                    guard evidenceUpper > evidenceLower,
                                          !activity.regions(Array(samples[evidenceLower..<evidenceUpper])).isEmpty else { continue }
                                }
                                let speech = (offset + start + region.start)..<(offset + start + region.end)
                                if !startedRecognition, case .lookahead(let window) = boundaryCheck, window.speechBlocksCut(speech) {
                                    return WindowPass(retry: .withoutLookahead(isMic: isMic))
                                }
                                startedRecognition = true
                                let expandedSamples: [Float]?
                                let overlap = max(0, previous - region.start) + max(0, region.end - next)
                                if region.end - region.start < 2, !region.recoveredSpeech, overlap <= 0.15 {
                                    let bounds = max(0, Int(region.start * 16000))..<min(samples.count, Int(region.end * 16000))
                                    let expansionPrevious = regions[..<index].map(\.end).max() ?? 0
                                    let expansionNext = index + 1 < regions.count ? regions[index + 1].start : duration
                                    let expanded = SpeechCoverage.safeExpansion(region: bounds, base: lower..<upper,
                                        previousEnd: max(0, Int(expansionPrevious * 16000)), nextStart: min(samples.count, Int(expansionNext * 16000)),
                                        sampleCount: samples.count, maximumPadding: 8000)
                                    expandedSamples = expanded.map { Array(samples[$0]) }
                                } else { expandedSamples = nil }
                                liveItems.append(LiveRegionItem(
                                    region: region, lower: lower, upper: upper, regionSamples: regionSamples,
                                    speech: speech, speechStart: region.start - Double(lower) / 16000,
                                    duration: region.end - region.start, expandedSamples: expandedSamples
                                ))
                            }

                            let liveWindows: [SpeechChunking.AcousticWindowGroup]
                            if !isMic && liveItems.count > 1 {
                                liveWindows = SpeechChunking.acousticWindows(liveItems.map {
                                    SpeechChunking.AcousticWindowTurn(
                                        sampleLower: $0.lower,
                                        sampleUpper: $0.upper,
                                        speechStart: $0.region.start,
                                        speechEnd: $0.region.end
                                    )
                                })
                            } else {
                                liveWindows = liveItems.indices.map {
                                    SpeechChunking.AcousticWindowGroup(
                                        indices: $0..<($0 + 1),
                                        sampleLower: liveItems[$0].lower,
                                        sampleUpper: liveItems[$0].upper
                                    )
                                }
                            }

                            func commitLiveItem(
                                _ item: LiveRegionItem,
                                recognized: RecognizedSpeech?,
                                scriptReading: IsolatedScriptReading?,
                                boundsLower: Int,
                                boundsUpper: Int
                            ) async {
                                guard let recognized else { return }
                                let region = item.region
                                let speaker = isMic ? "Я" : TranscriptSegment.unidentifiedSpeaker
                                var segment = TranscriptSegment(start: item.speech.lowerBound, end: item.speech.upperBound, speaker: speaker, text: recognized.text)
                                segment.independentRecognitionLanguage = recognized.independentLanguage
                                segment.audioFile = url.lastPathComponent
                                segment.embedding = region.embedding
                                segment.embeddingDuration = region.embeddingDuration
                                segment.speakerEvidenceIsMixed = region.speakerEvidenceIsMixed
                                if let range = region.embeddingRange {
                                    let input = SpeakerEmbeddingInput(range: range, exclusions: region.embeddingExclusions)
                                    segment.speakerEvidenceIsMixed = input.hasSustainedOverlap(sampleCount: samples.count,
                                        sampleRate: SpeakerEmbeddingExtractor.sampleRate)
                                    let evidence = voices?.embedding(samples, in: range, excluding: region.embeddingExclusions)
                                    segment.embedding = evidence?.vector
                                    segment.embeddingDuration = evidence?.duration
                                }
                                recognized.recordEvidence(for: segment.id, in: firstPass)
                                firstPass.scriptReadings[segment.id] = scriptReading
                                firstPass.bounds[segment.id] = (start + Double(boundsLower) / 16000)..<(start + Double(boundsUpper) / 16000)
                                if let gap = region.recoveryRange {
                                    firstPass.recoveredAudio[segment.id] = .init(
                                        gap: (start + Double(gap.lowerBound) / 16000)..<(start + Double(gap.upperBound) / 16000),
                                        evidence: (start + region.start)..<(start + region.end))
                                }
                                firstPass.segments.append(segment)
                                let regionEndSample = min(total, readRange.lowerBound + boundsUpper)
                                let regionAudioFraction = (Double(fileIndex) + Double(regionEndSample) / Double(max(1, total))) / Double(max(1, preparedFiles.count))
                                let rangeEndFraction = (Double(fileIndex) + Double(readRange.upperBound) / Double(max(1, total))) / Double(max(1, preparedFiles.count))
                                let regionProgress = progressScale.interpolate(progressScale.recognitionRange, unit: regionAudioFraction)
                                let regionCeiling = progressScale.ceiling(from: regionProgress,
                                    stepEnd: progressScale.interpolate(progressScale.recognitionRange, unit: rangeEndFraction),
                                    stageRange: progressScale.recognitionRange)
                                await reportUpdate(regionProgress, regionCeiling, Lfmt("Распознаю · %@", timecode(start + region.end)), true)
                            }

                            for win in liveWindows {
                                try Task.checkCancellation()
                                if win.indices.count == 1 {
                                    let item = liveItems[win.indices.lowerBound]
                                    let inferenceStarted = ContinuousClock.now
                                    var scriptReading: IsolatedScriptReading?
                                    let recognized = try await recognize(item.regionSamples, speechStart: item.speechStart,
                                        expandedSamples: item.expandedSamples, model: model,
                                        russian: russian, vocabulary: recognitionVocabulary,
                                        language: language, englishVocabulary: englishVocabulary,
                                        duration: item.duration, isMic: isMic,
                                        performance: performance,
                                        diagnostic: collectDiagnostics ? (item.speech.lowerBound, url.lastPathComponent) : nil,
                                        saveScriptReading: { scriptReading = $0 })
                                    try await pace(performance, after: inferenceStarted)
                                    await commitLiveItem(item, recognized: recognized, scriptReading: scriptReading,
                                                         boundsLower: item.lower, boundsUpper: item.upper)
                                } else {
                                    let windowSamples = Array(samples[win.sampleLower..<win.sampleUpper])
                                    let normWindow = AudioClipNormalization.normalizeForRecognition(windowSamples)
                                    let windowDuration = Double(windowSamples.count) / 16_000.0
                                    let inferenceStarted = ContinuousClock.now
                                    let primaryTimed = measureRecognition("parakeet") { model.generateTimed(normWindow) }
                                    let rawWindowAcoustic = acousticRecognition(windowSamples, using: russian, session: model, caller: "live-window")
                                    let usableWindowAcoustic: RecognitionAcousticResult?
                                    if let rwa = rawWindowAcoustic,
                                       rwa.words.isEmpty && !rwa.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        usableWindowAcoustic = nil
                                    } else {
                                        usableWindowAcoustic = rawWindowAcoustic
                                    }
                                    var localTurns: [Range<Double>] = []
                                    localTurns.reserveCapacity(win.indices.count)
                                    var prevTurnEnd = 0.0
                                    for itemIdx in win.indices {
                                        let item = liveItems[itemIdx]
                                        let rawStart = Double(item.lower - win.sampleLower) / 16_000.0 + item.speechStart
                                        let tStart = min(windowDuration, max(prevTurnEnd, rawStart))
                                        let tEnd = min(windowDuration, max(tStart, tStart + item.duration))
                                        localTurns.append(tStart..<tEnd)
                                        prevTurnEnd = tEnd
                                    }
                                    let projected = RecognitionTimedWords.projectWindowToTurns(
                                        turns: localTurns,
                                        primaryText: primaryTimed.output.text,
                                        primaryWords: primaryTimed.words,
                                        acousticResult: usableWindowAcoustic,
                                        windowDuration: windowDuration
                                    )
                                    for (offsetIdx, itemIdx) in win.indices.enumerated() {
                                        try Task.checkCancellation()
                                        let item = liveItems[itemIdx]
                                        let proj = projected[offsetIdx]
                                        var scriptReading: IsolatedScriptReading?
                                        if proj.needsIndividualFallback {
                                            let turnStarted = ContinuousClock.now
                                            let recognized = try await recognize(item.regionSamples, speechStart: item.speechStart,
                                                expandedSamples: item.expandedSamples, model: model,
                                                russian: russian, vocabulary: recognitionVocabulary,
                                                language: language, englishVocabulary: englishVocabulary,
                                                duration: item.duration, isMic: isMic,
                                                performance: performance,
                                                diagnostic: collectDiagnostics ? (item.speech.lowerBound, url.lastPathComponent) : nil,
                                                saveScriptReading: { scriptReading = $0 })
                                            try await pace(performance, after: turnStarted)
                                            await commitLiveItem(item, recognized: recognized, scriptReading: scriptReading,
                                                                 boundsLower: item.lower, boundsUpper: item.upper)
                                        } else {
                                            let firstWordSample = win.sampleLower + Int((proj.primaryWords.first!.start * 16_000.0).rounded(.down))
                                            let lastWordSample = win.sampleLower + Int((proj.primaryWords.last!.end * 16_000.0).rounded(.up))
                                            let effectiveLower = max(win.sampleLower, min(item.lower, firstWordSample - 4000))
                                            let effectiveUpper = min(win.sampleUpper, max(item.upper, lastWordSample + 4000))
                                            let effectiveSamples = Array(samples[effectiveLower..<effectiveUpper])
                                            let effectiveSpeechStart = max(0, item.speechStart + Double(item.lower - effectiveLower) / 16_000.0)
                                            let localOffset = Double(effectiveLower - win.sampleLower) / 16_000.0
                                            let effectiveDuration = Double(effectiveSamples.count) / 16_000.0
                                            let rebasedAcoustic: RecognitionAcousticResult?
                                            if usableWindowAcoustic != nil {
                                                let rebasedWords = proj.gigaWords.map { gw in
                                                    let s = min(effectiveDuration, max(0, gw.start - localOffset))
                                                    let e = min(effectiveDuration, max(s, gw.end - localOffset))
                                                    return RecognitionTimedWord(text: gw.text, start: s, end: e)
                                                }
                                                rebasedAcoustic = RecognitionAcousticResult(text: proj.gigaText, words: rebasedWords)
                                            } else {
                                                rebasedAcoustic = nil
                                            }
                                            if collectDiagnostics {
                                                contextDiagnostics.append(["kind": "primary", "engine": "parakeet-tdt-v3",
                                                    "start": String(item.speech.lowerBound), "track": url.lastPathComponent,
                                                    "source": proj.primaryText])
                                            }
                                            let recognized = try await recognize(effectiveSamples, speechStart: effectiveSpeechStart,
                                                expandedSamples: item.expandedSamples, model: model,
                                                russian: russian, vocabulary: recognitionVocabulary,
                                                language: language, englishVocabulary: englishVocabulary,
                                                duration: item.duration, isMic: isMic,
                                                performance: performance,
                                                diagnostic: collectDiagnostics ? (item.speech.lowerBound, url.lastPathComponent) : nil,
                                                saveScriptReading: { scriptReading = $0 },
                                                precomputedPrimary: STTOutput(text: proj.primaryText, segments: nil, language: nil),
                                                precomputedAcoustic: rebasedAcoustic)
                                            if offsetIdx == win.indices.count - 1 {
                                                try await pace(performance, after: inferenceStarted)
                                            }
                                            await commitLiveItem(item, recognized: recognized, scriptReading: scriptReading,
                                                                 boundsLower: effectiveLower, boundsUpper: effectiveUpper)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    position += samples.count
                    let fraction = (Double(fileIndex) + Double(position) / Double(max(1, total))) / Double(max(1, preparedFiles.count))
                    let recognitionProgress = progressScale.interpolate(progressScale.recognitionRange, unit: fraction)
                    let recognitionCeiling = progressScale.ceiling(from: recognitionProgress, stepEnd: recognitionProgress + 0.02, stageRange: progressScale.recognitionRange)
                    await reportUpdate(recognitionProgress, recognitionCeiling, Lfmt("Распознаю · %@", timecode(start + duration)), true)
                }
            }
        } else {
            // Batch 3-phase staged lifecycle keeps peak unified memory <= 3.2 GB:
            // Phase A: VAD + CoreML diarization -> release diarizer -> CPU embeddings -> release speaker/VAD models.
            // Phase B: Parakeet bf16 (batched) || GigaAM CPU (batched) -> precompute rare secondary Parakeet clips -> release Parakeet.
            // Phase C: Consolidated Qwen3-ASR verification in freed memory -> release Qwen.
            struct BatchRegionJob {
                let url: URL
                let track: String
                let offset: Double
                let isMic: Bool
                let windowStartSample: Int
                let windowSampleCount: Int
                var sampleLower: Int
                var sampleUpper: Int
                var speechStart: Double
                let speech: Range<Double>
                let duration: Double
                let recoveredSpeech: Bool
                let recoveredAudio: BatchTranscriptionCheckpoint.FirstPass.RecoveredAudio?
                let expandedRange: Range<Int>?
                var embedding: [Float]?
                var embeddingDuration: Double?
                var speakerEvidenceIsMixed: Bool?
                let pendingEmbeddingRange: Range<Int>?
                let pendingEmbeddingExclusions: [Range<Int>]
            }
            struct BatchRangePlan {
                let fileIndex: Int
                let track: String
                let url: URL
                let rangeIndex: Int
                let endSample: Int
                let totalSamples: Int
                let endSeconds: Double
                var jobs: [BatchRegionJob]
                var stitchedWithNext = false
            }
            struct BatchTrackPlan {
                let track: String
                let totalRangeCount: Int
                var ranges: [BatchRangePlan]
            }
            struct DeferredFirstPassJob {
                let segmentID: UUID
                let url: URL
                let sampleLower: Int
                let sampleUpper: Int
                let expandedRange: Range<Int>?
                let speechStart: Double
                let duration: Double
                let isMic: Bool
                let primaryOutput: STTOutput
                let acoustic: RecognitionAcousticResult?
                let diagnostic: (start: Double, track: String)?
            }

            var trackPlans: [BatchTrackPlan] = []
            if checkpoint?.firstPassComplete != true {
                let prepStart = progressScale.preparationRange.lowerBound
                let prepCeiling = progressScale.ceiling(from: prepStart, stepEnd: progressScale.preparationRange.upperBound,
                                                        stageRange: progressScale.preparationRange)
                await reportUpdate(prepStart, prepCeiling, L("Определяю речь и голоса"), true)
                let titanetURL = speakerDirectory.appendingPathComponent("titanet.onnx")
                let hasSpeakerModels = FileManager.default.fileExists(atPath: titanetURL.path)
                var activity: SpeechDetector?
                struct RemoteWorkItem: Sendable {
                    let fileIndex: Int
                    let track: String
                    let url: URL
                    let offset: Double
                    let rangeIndex: Int
                    let readRange: Range<Int>
                    let totalSamples: Int
                    let reader: PreparedTrackReader
                }
                struct RemoteWorkerJob: Sendable {
                    let url: URL
                    let track: String
                    let offset: Double
                    let isMic: Bool
                    let windowStartSample: Int
                    let windowSampleCount: Int
                    let sampleLower: Int
                    let sampleUpper: Int
                    let speechStart: Double
                    let speech: Range<Double>
                    let duration: Double
                    let recoveredSpeech: Bool
                    let recoveredGap: Range<Double>?
                    let recoveredEvidence: Range<Double>?
                    let expandedRange: Range<Int>?
                    let embedding: [Float]?
                    let embeddingDuration: Double?
                    let speakerEvidenceIsMixed: Bool?
                    let pendingEmbeddingRange: Range<Int>?
                    let pendingEmbeddingExclusions: [Range<Int>]
                }
                struct RemoteWorkerRangeResult: Sendable {
                    let rangeIndex: Int
                    let fileIndex: Int
                    let track: String
                    let url: URL
                    let endSample: Int
                    let totalSamples: Int
                    let endSeconds: Double
                    let jobs: [RemoteWorkerJob]
                }
                struct RemoteWorkerBatch: Sendable {
                    let results: [RemoteWorkerRangeResult]
                    let diarizationCalls: Int
                    let diarizationSeconds: Double
                    let loadCalls: Int
                    let loadSeconds: Double
                }

                let trackWeights = sortedFiles.map { $0.0.lastPathComponent.contains("-mic.") ? 0.25 : 1.0 }
                let totalTrackWeight = max(0.01, trackWeights.reduce(0, +))
                func checkpointTrackName(for url: URL) -> String {
                    (url == generated ? sourceMicrophone : nil)?.lastPathComponent ?? url.lastPathComponent
                }
                let pendingTracks = sortedFiles.indices.filter {
                    checkpoint?.completedTracks.contains(checkpointTrackName(for: sortedFiles[$0].0)) != true
                }
                var preDetected: [Int: [VoiceRegion]] = [:]
                if let remoteIndex = pendingTracks.first(where: { !sortedFiles[$0].0.lastPathComponent.contains("-mic.") }),
                   let micIndex = pendingTracks.first(where: { sortedFiles[$0].0.lastPathComponent.contains("-mic.") }) {
                    // Report both prepasses within the first pending track's VAD allocation.
                    // The rest of Phase A still reports progress in track order.
                    let startWeight = trackWeights.prefix(remoteIndex).reduce(0, +)
                    let start = progressScale.interpolate(progressScale.preparationRange, unit: startWeight / totalTrackWeight)
                    let end = progressScale.interpolate(progressScale.preparationRange,
                                                        unit: (startWeight + trackWeights[remoteIndex] * 0.20) / totalTrackWeight)
                    let readers = try [remoteIndex, micIndex].map { index in
                        (index: index, reader: try trackReader(for: sortedFiles[index].0))
                    }
                    if memoryPolicy.isConstrained {
                        let detector = try SpeechDetector()
                        activity = detector
                        for (slot, input) in readers.enumerated() {
                            try Task.checkCancellation()
                            let regions = try detector.regions(in: input.reader) { unit in
                                let fraction = (Double(slot) + unit) / Double(readers.count)
                                let value = start + (end - start) * fraction
                                reportFromSync(value, progressScale.ceiling(from: value, stepEnd: end,
                                               stageRange: progressScale.preparationRange), L("Определяю речь и голоса"))
                            }
                            preDetected[input.index] = regions
                        }
                    } else {
                        let prepassProgress = Mutex([0.0, 0.0])
                        let priority = performance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)
                        preDetected = try await withThrowingTaskGroup(of: (Int, [VoiceRegion]).self) { group in
                            for (slot, input) in readers.enumerated() {
                                group.addTask(priority: priority) {
                                    let detector = try SpeechDetector()
                                    let regions = try detector.regions(in: input.reader) { unit in
                                        let fraction = prepassProgress.withLock { values -> Double in
                                            values[slot] = unit
                                            return (values[0] + values[1]) / 2
                                        }
                                        let value = start + (end - start) * fraction
                                        reportFromSync(value, progressScale.ceiling(from: value, stepEnd: end,
                                                       stageRange: progressScale.preparationRange), L("Определяю речь и голоса"))
                                    }
                                    return (input.index, regions)
                                }
                            }
                            var results: [Int: [VoiceRegion]] = [:]
                            for try await (index, regions) in group { results[index] = regions }
                            return results
                        }
                    }
                }
                var elapsedTrackWeight = 0.0
                for (fileIndex, item) in sortedFiles.enumerated() {
                    let trackStartUnit = elapsedTrackWeight / totalTrackWeight
                    let trackWeight = trackWeights[fileIndex]
                    elapsedTrackWeight += trackWeight
                    let trackEndUnit = elapsedTrackWeight / totalTrackWeight
                    let trackRange = progressScale.interpolate(progressScale.preparationRange, unit: trackStartUnit)...progressScale.interpolate(progressScale.preparationRange, unit: trackEndUnit)
                    try Task.checkCancellation()
                    let (url, offset) = item
                    let track = checkpointTrackName(for: url)
                    if checkpoint?.completedTracks.contains(track) == true { continue }
                    let reader = try trackReader(for: url)
                    let total = reader.sampleCount
                    let isMic = url.lastPathComponent.contains("-mic.")
                    let runsDiarization = !isMic || hasSpeakerModels
                    let sampleRate = PreparedTrackReader.sampleRate
                    let completed = checkpoint?.rangesCompleted[track] ?? 0
                    let vadShare = runsDiarization ? 0.20 : 0.85
                    let vadEndFraction = progressScale.interpolate(trackRange, unit: vadShare)
                    let speechRegions: [VoiceRegion]
                    if let detected = preDetected.removeValue(forKey: fileIndex) {
                        speechRegions = detected
                    } else {
                        let detector: SpeechDetector
                        if let activity { detector = activity }
                        else {
                            detector = try SpeechDetector()
                            activity = detector
                        }
                        speechRegions = try detector.regions(in: reader) { unit in
                            let f = progressScale.interpolate(trackRange, unit: unit * vadShare)
                            let end = runsDiarization ? vadEndFraction : trackRange.upperBound
                            reportFromSync(f, progressScale.ceiling(from: f, stepEnd: end, stageRange: trackRange),
                                           L("Определяю речь и голоса"))
                        }
                    }

                    if isMic && !hasSpeakerModels {
                        let detected = speechRegions.map {
                            Int(($0.start * 16000).rounded())..<Int(($0.end * 16000).rounded())
                        }
                        let ranges = SpeechCoverage.joinNearby(detected, maximumGap: 12_800, maximumLength: 960_000,
                            shortTurnLength: 48_000, maximumShortTurnGap: 4_000).map {
                            VoiceRegion(start: Double($0.lowerBound) / 16000, end: Double($0.upperBound) / 16000, embedding: nil)
                        }
                        var rangePlans: [BatchRangePlan] = []
                        for (rangeIndex, range) in ranges.enumerated().dropFirst(completed) {
                            try Task.checkCancellation()
                            let lower = max(0, min(total, Int(range.start * sampleRate)))
                            let upper = max(lower, min(total, Int(ceil(range.end * sampleRate))))
                            guard upper > lower else { continue }
                            let original = lower..<upper
                            let padding = Int(0.25 * sampleRate)
                            let previousEnd = rangeIndex > 0
                                ? Int(ceil(ranges[..<rangeIndex].map(\.end).max()! * sampleRate)) : lower - 2 * padding
                            let nextStart = rangeIndex + 1 < ranges.count
                                ? Int(ranges[rangeIndex + 1].start * sampleRate) : upper + 2 * padding
                            let readRange = SpeechCoverage.safeExpansion(region: original, base: original, previousEnd: previousEnd,
                                nextStart: nextStart, sampleCount: total, maximumPadding: padding) ?? original
                            let samples = reader.samples(at: Int64(readRange.lowerBound), count: readRange.count)
                            let start = Double(readRange.lowerBound) / sampleRate
                            let duration = Double(samples.count) / sampleRate
                            var jobs: [BatchRegionJob] = []
                            if !samples.isEmpty {
                                let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)
                                if energy > 0.000001 {
                                    let initial = [VoiceRegion(start: max(0, range.start - start), end: min(duration, range.end - start), embedding: nil)]
                                    let regions = initial.flatMap { region -> [VoiceRegion] in
                                        let rLo = max(0, Int(region.start * 16000))
                                        let rHi = min(samples.count, Int(region.end * 16000))
                                        guard rHi > rLo else { return [] }
                                        return SpeechChunking.ranges(in: samples, range: rLo..<rHi).map { chunk in
                                            VoiceRegion(start: Double(chunk.lowerBound) / 16000, end: Double(chunk.upperBound) / 16000,
                                                embedding: nil, recoveredSpeech: false)
                                        }
                                    }
                                    for (index, region) in regions.enumerated() {
                                        let previous = regions[..<index].map(\.end).max() ?? 0
                                        let next = index + 1 < regions.count ? regions[index + 1].start : duration
                                        let leadingDivisor = index == 0 ? 1.0 : 2.0
                                        let trailingDivisor = index == regions.count - 1 ? 1.0 : 2.0
                                        let leading = min(0.25, max(0, (region.start - previous) / leadingDivisor))
                                        let trailing = min(0.25, max(0, (next - region.end) / trailingDivisor))
                                        let rLower = max(0, Int((region.start - leading) * 16000))
                                        let rUpper = min(samples.count, Int((region.end + trailing) * 16000))
                                        guard rUpper > rLower else { continue }
                                        let speech = (offset + start + region.start)..<(offset + start + region.end)
                                        let expandedRange: Range<Int>?
                                        let overlap = max(0, previous - region.start) + max(0, region.end - next)
                                        if region.end - region.start < 2, overlap <= 0.15 {
                                            let bounds = max(0, Int(region.start * 16000))..<min(samples.count, Int(region.end * 16000))
                                            if let expanded = SpeechCoverage.safeExpansion(region: bounds, base: rLower..<rUpper,
                                                previousEnd: max(0, Int(previous * 16000)), nextStart: min(samples.count, Int(next * 16000)),
                                                sampleCount: samples.count, maximumPadding: 8000) {
                                                expandedRange = (readRange.lowerBound + expanded.lowerBound)..<(readRange.lowerBound + expanded.upperBound)
                                            } else { expandedRange = nil }
                                        } else { expandedRange = nil }
                                        jobs.append(BatchRegionJob(
                                            url: url, track: track, offset: offset, isMic: true,
                                            windowStartSample: readRange.lowerBound, windowSampleCount: samples.count,
                                            sampleLower: readRange.lowerBound + rLower, sampleUpper: readRange.lowerBound + rUpper,
                                            speechStart: region.start - Double(rLower) / 16000,
                                            speech: speech, duration: region.end - region.start,
                                            recoveredSpeech: false, recoveredAudio: nil,
                                            expandedRange: expandedRange,
                                            embedding: nil, embeddingDuration: nil,
                                            speakerEvidenceIsMixed: nil,
                                            pendingEmbeddingRange: nil, pendingEmbeddingExclusions: []
                                        ))
                                    }
                                }
                            }
                            rangePlans.append(BatchRangePlan(
                                fileIndex: fileIndex, track: track, url: url, rangeIndex: rangeIndex,
                                endSample: readRange.upperBound, totalSamples: total,
                                endSeconds: start + duration, jobs: jobs
                            ))
                        }
                        trackPlans.append(BatchTrackPlan(track: track, totalRangeCount: ranges.count, ranges: rangePlans))
                        await reportUpdate(trackRange.upperBound,
                                           progressScale.ceiling(from: trackRange.upperBound, stepEnd: progressScale.preparationRange.upperBound, stageRange: progressScale.preparationRange),
                                           L("Определяю речь и голоса"), true)
                    } else {
                        // Pre-segment remote track with Silero VAD so long user-only pauses
                        // skip diarization, then split active spans at quiet 45..60s boundaries.
                        let sr = Int(sampleRate)
                        let vadDetected = speechRegions.compactMap { region -> Range<Int>? in
                            let lo = max(0, Int((region.start * sampleRate).rounded()) - sr)
                            let hi = min(total, Int((region.end * sampleRate).rounded()) + sr)
                            return hi > lo ? lo..<hi : nil
                        }
                        let windows: [Range<Int>]
                        if vadDetected.isEmpty && total <= 120 * sr {
                            windows = SpeechChunking.remoteWindows(totalSamples: total, sampleRate: sr) { slice in
                                reader.samples(at: Int64(slice.lowerBound), count: slice.count)
                            }
                        } else {
                            let speechSpans = SpeechCoverage.joinNearby(vadDetected, maximumGap: 15 * sr, maximumLength: .max)
                            windows = speechSpans.flatMap { span in
                                SpeechChunking.remoteWindows(in: span, sampleRate: sr) { slice in
                                    reader.samples(at: Int64(slice.lowerBound), count: slice.count)
                                }
                            }
                        }
                        var workItems: [RemoteWorkItem] = []
                        workItems.reserveCapacity(max(0, windows.count - completed))
                        for (rangeIndex, window) in windows.enumerated().dropFirst(completed) {
                            let lower = max(0, min(total, window.lowerBound))
                            let upper = max(lower, min(total, window.upperBound))
                            guard upper > lower else { continue }
                            workItems.append(RemoteWorkItem(
                                fileIndex: fileIndex, track: track, url: url, offset: offset,
                                rangeIndex: rangeIndex, readRange: lower..<upper, totalSamples: total, reader: reader
                            ))
                        }
                        var rangePlans: [BatchRangePlan] = []
                        if !workItems.isEmpty {
                            let dirURL = speakerDirectory
                            let segURL = dirURL.appendingPathComponent("segmentation.onnx")
                            let useSpeakers = hasSpeakerModels
                            let workerPriority = performance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)
                            let embWorkers = min(workItems.count, SpeakerEngine.batchEmbeddingWorkerCount(for: performance.mode, isConstrainedMemory: memoryPolicy.isConstrained))
                            let embThreads: Int32 = embWorkers > 1 ? 2 : SpeakerEngine.batchThreadCount(for: performance.mode, isConstrainedMemory: memoryPolicy.isConstrained)
                            let activePressureMonitor = pressureMonitor ?? liveMemoryPressureMonitor
                            let directProbe: PyannoteSegmenter? = useSpeakers
                                ? measureRecognition("speakerLoad") { PyannoteSegmenter(modelURL: segURL, numThreads: 2) }
                                : nil
                            let stage2Results: [RemoteWorkerRangeResult]
                            if let firstSegmenter = directProbe {
                                // Unified Phase A (direct ONNX Runtime pyannote-segmentation-3.0):
                                // 2 CPU workers x 2 threads each hold lightweight segmentation.onnx (1.5 MB),
                                // Silero VAD (0.6 MB), and standalone TitaNet (97 MB), reading each window's
                                // PCM once and eliminating Sherpa's ~4,200 redundant internal TitaNet calls
                                // as well as CoreML's ~0.6 GB unfreeable memory residual.
                                let workSnapshot = workItems
                                let workOrder = TranscriptionPerformance.longestFirstIndices(in: workSnapshot, size: \.readRange.count)
                                let nextWork = Mutex(0)
                                let completedDirectWindows = Mutex(0)
                                let directWindowCount = max(1, workSnapshot.count)
                                await reportUpdate(vadEndFraction,
                                                   progressScale.ceiling(from: vadEndFraction,
                                                                         stepEnd: progressScale.interpolate(trackRange, unit: 0.20 + 0.80 / Double(directWindowCount)),
                                                                         stageRange: trackRange),
                                                   L("Определяю речь и голоса"), true)
                                struct DirectWorkerChunk: Sendable {
                                    let results: [RemoteWorkerRangeResult]
                                    let diarCalls: Int
                                    let diarSeconds: Double
                                    let embCalls: Int
                                    let embSeconds: Double
                                }
                                let segSeed = Mutex<PyannoteSegmenter?>(firstSegmenter)
                                let chunks: [DirectWorkerChunk] = try await withThrowingTaskGroup(of: DirectWorkerChunk.self) { group in
                                    for _ in 0..<embWorkers {
                                        group.addTask(priority: workerPriority) {
                                            let segmenter = segSeed.withLock { seed -> PyannoteSegmenter? in
                                                let existing = seed
                                                seed = nil
                                                return existing
                                            } ?? PyannoteSegmenter(modelURL: segURL, numThreads: 2)
                                            var workerActivity: SpeechDetector?
                                            func ensureActivity() throws -> SpeechDetector {
                                                if let workerActivity { return workerActivity }
                                                let detector = try SpeechDetector()
                                                workerActivity = detector
                                                return detector
                                            }
                                            let extractor = try SpeakerEmbeddingExtractor(model: titanetURL, numThreads: embThreads)
                                            let embSampleRate = SpeakerEmbeddingExtractor.sampleRate
                                            var localResults: [RemoteWorkerRangeResult] = []
                                            var localDiarCalls = 0
                                            var localDiarSeconds = 0.0
                                            var localEmbCalls = 0
                                            var localEmbSeconds = 0.0
                                            func extractEmbedding(_ excerpt: [Float]) -> [Float]? {
                                                let t0 = ProcessInfo.processInfo.systemUptime
                                                let vector = extractor.vector(excerpt)
                                                localEmbSeconds += ProcessInfo.processInfo.systemUptime - t0
                                                localEmbCalls += 1
                                                return vector
                                            }
                                            while true {
                                                try Task.checkCancellation()
                                                let idx: Int? = nextWork.withLock { cursor in
                                                    guard cursor < workOrder.count else { return nil }
                                                    let index = workOrder[cursor]
                                                    cursor += 1
                                                    return index
                                                }
                                                guard let idx else { break }
                                                let windowStarted = ContinuousClock.now
                                                let work = workSnapshot[idx]
                                                let start = Double(work.readRange.lowerBound) / sampleRate
                                                let duration = Double(work.readRange.count) / sampleRate
                                                let samples = work.reader.samples(at: Int64(work.readRange.lowerBound), count: work.readRange.count)
                                                var jobs: [RemoteWorkerJob] = []
                                                if !samples.isEmpty {
                                                    let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)
                                                    if energy > 0.000001 {
                                                        var regions: [VoiceRegion] = []
                                                        if let segmenter {
                                                            let t0 = ProcessInfo.processInfo.systemUptime
                                                            regions = segmenter.regions(in: samples) ?? []
                                                            localDiarSeconds += ProcessInfo.processInfo.systemUptime - t0
                                                            localDiarCalls += 1
                                                        }
                                                        func sampleRange(_ region: VoiceRegion) -> Range<Int> {
                                                            Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                                        }
                                                        let speech = (!speechRegions.isEmpty
                                                            ? Self.slicedSpeechRegions(from: speechRegions, in: work.readRange, sampleRate: sampleRate)
                                                            : try ensureActivity().regions(samples)).map(sampleRange)
                                                        let covered = regions.enumerated().map { index, region in
                                                            let previous = regions[..<index].map(\.end).max() ?? 0
                                                            let next = index + 1 < regions.count ? regions[index + 1].start : duration
                                                            let leading = min(0.25, max(0, (region.start - previous) / 2))
                                                            let trailing = min(0.25, max(0, (next - region.end) / 2))
                                                            return Int((region.start - leading) * 16000)..<min(samples.count, Int((region.end + trailing) * 16000))
                                                        }
                                                        let missing = SpeechCoverage.uncovered(speech: speech,
                                                            covered: covered, sampleCount: samples.count,
                                                            minimumPartialLength: 4800)
                                                        let protectedShortSpeech = SpeechCoverage.shortSpeechHiddenByPadding(speech: speech,
                                                            diarized: regions.map(sampleRange), padded: covered, sampleCount: samples.count,
                                                            maximumLength: 8000, minimumPartialLength: 4800) { turn in
                                                                (try? ensureActivity().regions(Array(samples[turn])).isEmpty) == false
                                                            }
                                                        regions += missing.flatMap { gap -> [VoiceRegion] in
                                                            SpeakerRecovery.recover(in: samples, range: gap, sampleRate: embSampleRate) { excerpt in
                                                                extractEmbedding(Array(samples[excerpt]))
                                                            }.map { evidence in
                                                                VoiceRegion(start: Double(evidence.range.lowerBound) / Double(embSampleRate),
                                                                    end: Double(evidence.range.upperBound) / Double(embSampleRate),
                                                                    embedding: evidence.vector,
                                                                    embeddingDuration: evidence.vector == nil ? nil : Double(evidence.range.count) / Double(embSampleRate),
                                                                    recoveredSpeech: true, recoveryRange: gap)
                                                            }
                                                        }
                                                        regions += protectedShortSpeech.map { turn in
                                                            VoiceRegion(start: Double(turn.lowerBound) / 16000, end: Double(turn.upperBound) / 16000,
                                                                embedding: nil, recoveredSpeech: true, recoveryRange: turn)
                                                        }
                                                        regions.sort { $0.start < $1.start }
                                                        regions = regions.flatMap { region -> [VoiceRegion] in
                                                            let lower = max(0, Int(region.start * 16000))
                                                            let upper = min(samples.count, Int(region.end * 16000))
                                                            guard upper > lower else { return [] }
                                                            if region.recoveredSpeech, upper - lower <= 24 * 16_000 + 1 { return [region] }
                                                            let chunks = SpeechChunking.ranges(in: samples, range: lower..<upper)
                                                            return chunks.map { chunk in
                                                                let input = SpeakerEmbeddingInput.forChunk(chunk, chunkCount: chunks.count,
                                                                    originalRange: region.embeddingRange, exclusions: region.embeddingExclusions,
                                                                    isMicrophone: isMic, recoveredSpeech: region.recoveredSpeech, allowMicrophone: true)
                                                                return VoiceRegion(start: Double(chunk.lowerBound) / 16000, end: Double(chunk.upperBound) / 16000,
                                                                    embedding: nil, recoveredSpeech: region.recoveredSpeech,
                                                                    embeddingExclusions: input?.exclusions ?? [], embeddingRange: input?.range)
                                                            }
                                                        }
                                                        for (index, region) in regions.enumerated() {
                                                            let previous = regions[..<index].filter { !$0.recoveredSpeech }.map(\.end).max() ?? 0
                                                            let next = regions.dropFirst(index + 1).first { !$0.recoveredSpeech }?.start ?? duration
                                                            let leadingDivisor = isMic && index == 0 ? 1.0 : 2.0
                                                            let trailingDivisor = isMic && index == regions.count - 1 ? 1.0 : 2.0
                                                            let leading = region.recoveredSpeech ? 0 : min(0.25, max(0, (region.start - previous) / leadingDivisor))
                                                            let trailing = region.recoveredSpeech ? 0 : min(0.25, max(0, (next - region.end) / trailingDivisor))
                                                            var rLower = max(0, Int((region.start - leading) * 16000))
                                                            var rUpper = min(samples.count, Int((region.end + trailing) * 16000))
                                                            if let gap = region.recoveryRange {
                                                                let evidence = Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                                                let ctxRange = SpeakerRecovery.recognitionRange(for: evidence, in: gap, padding: 1920)
                                                                rLower = max(0, ctxRange.lowerBound)
                                                                rUpper = min(samples.count, ctxRange.upperBound)
                                                            }
                                                            guard rUpper > rLower else { continue }
                                                            if !region.recoveredSpeech, !protectedShortSpeech.isEmpty {
                                                                let evidence = Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                                                let trimmed = SpeechCoverage.trimPadding(rLower..<rUpper, around: evidence, avoiding: protectedShortSpeech)
                                                                rLower = trimmed.lowerBound
                                                                rUpper = trimmed.upperBound
                                                            }
                                                            if region.recoveredSpeech {
                                                                let evidenceLower = max(0, Int((region.start * 16000).rounded()))
                                                                let evidenceUpper = min(samples.count, Int((region.end * 16000).rounded()))
                                                                guard evidenceUpper > evidenceLower,
                                                                      !(try ensureActivity().regions(Array(samples[evidenceLower..<evidenceUpper])).isEmpty) else { continue }
                                                            }
                                                            let speechRange = (work.offset + start + region.start)..<(work.offset + start + region.end)
                                                            let expandedRange: Range<Int>?
                                                            let overlap = max(0, previous - region.start) + max(0, region.end - next)
                                                            if region.end - region.start < 2, (!region.recoveredSpeech || isMic), overlap <= 0.15 {
                                                                let bounds = max(0, Int(region.start * 16000))..<min(samples.count, Int(region.end * 16000))
                                                                let expansionPrevious = regions[..<index].map(\.end).max() ?? 0
                                                                let expansionNext = index + 1 < regions.count ? regions[index + 1].start : duration
                                                                if let expanded = SpeechCoverage.safeExpansion(region: bounds, base: rLower..<rUpper,
                                                                    previousEnd: max(0, Int(expansionPrevious * 16000)), nextStart: min(samples.count, Int(expansionNext * 16000)),
                                                                    sampleCount: samples.count, maximumPadding: 8000) {
                                                                    expandedRange = (work.readRange.lowerBound + expanded.lowerBound)..<(work.readRange.lowerBound + expanded.upperBound)
                                                                } else { expandedRange = nil }
                                                            } else { expandedRange = nil }
                                                            var embedding = region.embedding
                                                            var embeddingDuration = region.embeddingDuration
                                                            var mixed = region.speakerEvidenceIsMixed
                                                            if let embRange = region.embeddingRange {
                                                                let input = SpeakerEmbeddingInput(range: embRange, exclusions: region.embeddingExclusions)
                                                                mixed = input.hasSustainedOverlap(sampleCount: samples.count, sampleRate: embSampleRate)
                                                                if let excerpt = input.cleanRange(sampleCount: samples.count,
                                                                    minimumSamples: SpeakerEmbeddingExtractor.minimumSamples, maximumSamples: embSampleRate * 8),
                                                                   let vector = extractEmbedding(Array(samples[excerpt])) {
                                                                    embedding = vector
                                                                    embeddingDuration = Double(excerpt.count) / Double(embSampleRate)
                                                                }
                                                            }
                                                            let recGap: Range<Double>? = region.recoveryRange.map { gap in
                                                                (start + Double(gap.lowerBound) / 16000)..<(start + Double(gap.upperBound) / 16000)
                                                            }
                                                            let recEvidence: Range<Double>? = region.recoveryRange == nil ? nil
                                                                : (start + region.start)..<(start + region.end)
                                                            jobs.append(RemoteWorkerJob(
                                                                url: work.url, track: work.track, offset: work.offset, isMic: isMic,
                                                                windowStartSample: work.readRange.lowerBound, windowSampleCount: samples.count,
                                                                sampleLower: work.readRange.lowerBound + rLower, sampleUpper: work.readRange.lowerBound + rUpper,
                                                                speechStart: region.start - Double(rLower) / 16000,
                                                                speech: speechRange, duration: region.end - region.start,
                                                                recoveredSpeech: region.recoveredSpeech,
                                                                recoveredGap: recGap, recoveredEvidence: recEvidence,
                                                                expandedRange: expandedRange,
                                                                embedding: embedding, embeddingDuration: embeddingDuration,
                                                                speakerEvidenceIsMixed: mixed,
                                                                pendingEmbeddingRange: nil,
                                                                pendingEmbeddingExclusions: []
                                                            ))
                                                        }
                                                    }
                                                }
                                                localResults.append(RemoteWorkerRangeResult(
                                                    rangeIndex: work.rangeIndex, fileIndex: work.fileIndex, track: work.track,
                                                    url: work.url, endSample: work.readRange.upperBound,
                                                    totalSamples: work.totalSamples, endSeconds: start + duration, jobs: jobs
                                                ))
                                                let done = completedDirectWindows.withLock { count -> Int in
                                                    count += 1
                                                    return count
                                                }
                                                let u = 0.20 + 0.80 * Double(done) / Double(directWindowCount)
                                                let nextU = 0.20 + 0.80 * Double(min(done + 1, directWindowCount)) / Double(directWindowCount)
                                                let f = progressScale.interpolate(trackRange, unit: u)
                                                let nextF = progressScale.interpolate(trackRange, unit: nextU)
                                                reportFromSync(f, progressScale.ceiling(from: f, stepEnd: nextF, stageRange: trackRange),
                                                               L("Определяю речь и голоса"))
                                                if memoryPolicy.isConstrained {
                                                    let pressure = activePressureMonitor?.currentLevel ?? .normal
                                                    try await performance.paceClip(after: windowStarted, memoryPressure: pressure)
                                                }
                                            }
                                            return DirectWorkerChunk(results: localResults,
                                                                     diarCalls: localDiarCalls, diarSeconds: localDiarSeconds,
                                                                     embCalls: localEmbCalls, embSeconds: localEmbSeconds)
                                        }
                                    }
                                    var all: [DirectWorkerChunk] = []
                                    for try await chunk in group { all.append(chunk) }
                                    return all
                                }
                                var combined: [RemoteWorkerRangeResult] = []
                                for c in chunks {
                                    combined.append(contentsOf: c.results)
                                    if performanceDiagnostics != nil {
                                        performanceDiagnostics?["diarizationDirectActive"] = 1
                                        performanceDiagnostics?["diarizationCalls", default: 0] += Double(c.diarCalls)
                                        performanceDiagnostics?["diarizationSeconds", default: 0] += c.diarSeconds
                                        performanceDiagnostics?["speakerEmbeddingCalls", default: 0] += Double(c.embCalls)
                                        performanceDiagnostics?["speakerEmbeddingSeconds", default: 0] += c.embSeconds
                                    }
                                }
                                stage2Results = combined
                            } else {
                                // Fallback when direct ORT segmentation metadata/ABI is unavailable:
                                // Stage A1 (Sherpa diarizer) -> release -> Stage A2 (CPU embeddings).
                                struct DiarizedWindow: Sendable {
                                    let work: RemoteWorkItem
                                    let active: Bool
                                    let regions: [VoiceRegion]
                                }
                                var diarizedWindows: [DiarizedWindow] = []
                                diarizedWindows.reserveCapacity(workItems.count)
                                do {
                                    var workerVoices: SpeakerEngine?
                                    if useSpeakers {
                                        workerVoices = try measureRecognition("speakerLoad") {
                                            try SpeakerEngine(directory: dirURL, numThreads: 2,
                                                              embeddingThreads: 2, provider: "coreml")
                                        }
                                    }
                                    let fallbackWindowCount = max(1, workItems.count)
                                    await reportUpdate(vadEndFraction,
                                                       progressScale.ceiling(from: vadEndFraction,
                                                                             stepEnd: progressScale.interpolate(trackRange, unit: 0.20 + 0.40 / Double(fallbackWindowCount)),
                                                                             stageRange: trackRange),
                                                       L("Определяю речь и голоса"), true)
                                    for (workOffset, work) in workItems.enumerated() {
                                        try Task.checkCancellation()
                                        let windowStarted = ContinuousClock.now
                                        let samples = work.reader.samples(at: Int64(work.readRange.lowerBound), count: work.readRange.count)
                                        var active = false
                                        var regions: [VoiceRegion] = []
                                        if !samples.isEmpty {
                                            let energy = samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)
                                            if energy > 0.000001 {
                                                active = true
                                                if let workerVoices {
                                                    regions = measureRecognition("diarization") {
                                                        workerVoices.regions(samples, extractEmbeddings: false)
                                                    }
                                                }
                                            }
                                        }
                                        diarizedWindows.append(DiarizedWindow(work: work, active: active, regions: regions))
                                        let u = 0.20 + 0.40 * Double(workOffset + 1) / Double(fallbackWindowCount)
                                        let nextU = 0.20 + 0.40 * Double(min(workOffset + 2, fallbackWindowCount)) / Double(fallbackWindowCount)
                                        let f = progressScale.interpolate(trackRange, unit: u)
                                        let nextF = progressScale.interpolate(trackRange, unit: nextU)
                                        await reportUpdate(f, progressScale.ceiling(from: f, stepEnd: nextF, stageRange: trackRange),
                                                           L("Определяю речь и голоса"), true)
                                        if memoryPolicy.isConstrained {
                                            try await paceClip(performance, after: windowStarted)
                                        }
                                    }
                                    workerVoices?.releaseDiarizer()
                                    workerVoices = nil
                                }
                                malloc_zone_pressure_relief(nil, 0)

                                let diarizedSnapshot = diarizedWindows
                                let nextStage2 = Mutex(0)
                                let completedStage2 = Mutex(0)
                                let stage2Count = max(1, diarizedSnapshot.count)
                                stage2Results = try await withThrowingTaskGroup(of: [RemoteWorkerRangeResult].self) { group in
                                    for _ in 0..<embWorkers {
                                        group.addTask(priority: workerPriority) {
                                            var workerActivity: SpeechDetector?
                                            func ensureActivity() throws -> SpeechDetector {
                                                if let workerActivity { return workerActivity }
                                                let detector = try SpeechDetector()
                                                workerActivity = detector
                                                return detector
                                            }
                                            let extractor = useSpeakers ? try SpeakerEmbeddingExtractor(model: titanetURL, numThreads: embThreads) : nil
                                            let embSampleRate = SpeakerEmbeddingExtractor.sampleRate
                                            var localResults: [RemoteWorkerRangeResult] = []
                                            while true {
                                                try Task.checkCancellation()
                                                let idx: Int? = nextStage2.withLock { cursor in
                                                    guard cursor < diarizedSnapshot.count else { return nil }
                                                    let current = cursor
                                                    cursor += 1
                                                    return current
                                                }
                                                guard let idx else { break }
                                                let windowStarted = ContinuousClock.now
                                                let item = diarizedSnapshot[idx]
                                                let work = item.work
                                                let start = Double(work.readRange.lowerBound) / sampleRate
                                                let duration = Double(work.readRange.count) / sampleRate
                                                var jobs: [RemoteWorkerJob] = []
                                                if item.active {
                                                    let samples = work.reader.samples(at: Int64(work.readRange.lowerBound), count: work.readRange.count)
                                                    var regions = item.regions
                                                    func sampleRange(_ region: VoiceRegion) -> Range<Int> {
                                                        Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                                    }
                                                    let speech = (!speechRegions.isEmpty
                                                        ? Self.slicedSpeechRegions(from: speechRegions, in: work.readRange, sampleRate: sampleRate)
                                                        : try ensureActivity().regions(samples)).map(sampleRange)
                                                    let covered = regions.enumerated().map { index, region in
                                                        let previous = regions[..<index].map(\.end).max() ?? 0
                                                        let next = index + 1 < regions.count ? regions[index + 1].start : duration
                                                        let leading = min(0.25, max(0, (region.start - previous) / 2))
                                                        let trailing = min(0.25, max(0, (next - region.end) / 2))
                                                        return Int((region.start - leading) * 16000)..<min(samples.count, Int((region.end + trailing) * 16000))
                                                    }
                                                    let missing = SpeechCoverage.uncovered(speech: speech,
                                                        covered: covered, sampleCount: samples.count,
                                                        minimumPartialLength: 4800)
                                                    let protectedShortSpeech = SpeechCoverage.shortSpeechHiddenByPadding(speech: speech,
                                                        diarized: regions.map(sampleRange), padded: covered, sampleCount: samples.count,
                                                        maximumLength: 8000, minimumPartialLength: 4800) { turn in
                                                            (try? ensureActivity().regions(Array(samples[turn])).isEmpty) == false
                                                        }
                                                    regions += missing.flatMap { gap -> [VoiceRegion] in
                                                        guard let extractor else {
                                                            return [VoiceRegion(start: Double(gap.lowerBound) / 16000, end: Double(gap.upperBound) / 16000,
                                                                                embedding: nil, recoveredSpeech: true)]
                                                        }
                                                        return SpeakerRecovery.recover(in: samples, range: gap, sampleRate: embSampleRate) { excerpt in
                                                            extractor.vector(Array(samples[excerpt]))
                                                        }.map { evidence in
                                                            VoiceRegion(start: Double(evidence.range.lowerBound) / Double(embSampleRate),
                                                                end: Double(evidence.range.upperBound) / Double(embSampleRate),
                                                                embedding: evidence.vector,
                                                                embeddingDuration: evidence.vector == nil ? nil : Double(evidence.range.count) / Double(embSampleRate),
                                                                recoveredSpeech: true, recoveryRange: gap)
                                                        }
                                                    }
                                                    regions += protectedShortSpeech.map { turn in
                                                        VoiceRegion(start: Double(turn.lowerBound) / 16000, end: Double(turn.upperBound) / 16000,
                                                            embedding: nil, recoveredSpeech: true, recoveryRange: turn)
                                                    }
                                                    regions.sort { $0.start < $1.start }
                                                    regions = regions.flatMap { region -> [VoiceRegion] in
                                                        let lower = max(0, Int(region.start * 16000))
                                                        let upper = min(samples.count, Int(region.end * 16000))
                                                        guard upper > lower else { return [] }
                                                        if region.recoveredSpeech, upper - lower <= 24 * 16_000 + 1 { return [region] }
                                                        let chunks = SpeechChunking.ranges(in: samples, range: lower..<upper)
                                                        return chunks.map { chunk in
                                                            let input = SpeakerEmbeddingInput.forChunk(chunk, chunkCount: chunks.count,
                                                                originalRange: region.embeddingRange, exclusions: region.embeddingExclusions,
                                                                isMicrophone: isMic, recoveredSpeech: region.recoveredSpeech, allowMicrophone: true)
                                                            return VoiceRegion(start: Double(chunk.lowerBound) / 16000, end: Double(chunk.upperBound) / 16000,
                                                                embedding: nil, recoveredSpeech: region.recoveredSpeech,
                                                                embeddingExclusions: input?.exclusions ?? [], embeddingRange: input?.range)
                                                        }
                                                    }
                                                    for (index, region) in regions.enumerated() {
                                                        let previous = regions[..<index].filter { !$0.recoveredSpeech }.map(\.end).max() ?? 0
                                                        let next = regions.dropFirst(index + 1).first { !$0.recoveredSpeech }?.start ?? duration
                                                        let leadingDivisor = isMic && index == 0 ? 1.0 : 2.0
                                                        let trailingDivisor = isMic && index == regions.count - 1 ? 1.0 : 2.0
                                                        let leading = region.recoveredSpeech ? 0 : min(0.25, max(0, (region.start - previous) / leadingDivisor))
                                                        let trailing = region.recoveredSpeech ? 0 : min(0.25, max(0, (next - region.end) / trailingDivisor))
                                                        var rLower = max(0, Int((region.start - leading) * 16000))
                                                        var rUpper = min(samples.count, Int((region.end + trailing) * 16000))
                                                        if let gap = region.recoveryRange {
                                                            let evidence = Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                                            let ctxRange = SpeakerRecovery.recognitionRange(for: evidence, in: gap, padding: 1920)
                                                            rLower = max(0, ctxRange.lowerBound)
                                                            rUpper = min(samples.count, ctxRange.upperBound)
                                                        }
                                                        guard rUpper > rLower else { continue }
                                                        if !region.recoveredSpeech, !protectedShortSpeech.isEmpty {
                                                            let evidence = Int((region.start * 16000).rounded())..<Int((region.end * 16000).rounded())
                                                            let trimmed = SpeechCoverage.trimPadding(rLower..<rUpper, around: evidence, avoiding: protectedShortSpeech)
                                                            rLower = trimmed.lowerBound
                                                            rUpper = trimmed.upperBound
                                                        }
                                                        if region.recoveredSpeech {
                                                            let evidenceLower = max(0, Int((region.start * 16000).rounded()))
                                                            let evidenceUpper = min(samples.count, Int((region.end * 16000).rounded()))
                                                            guard evidenceUpper > evidenceLower,
                                                                  !(try ensureActivity().regions(Array(samples[evidenceLower..<evidenceUpper])).isEmpty) else { continue }
                                                        }
                                                        let speechRange = (work.offset + start + region.start)..<(work.offset + start + region.end)
                                                        let expandedRange: Range<Int>?
                                                        let overlap = max(0, previous - region.start) + max(0, region.end - next)
                                                        if region.end - region.start < 2, (!region.recoveredSpeech || isMic), overlap <= 0.15 {
                                                            let bounds = max(0, Int(region.start * 16000))..<min(samples.count, Int(region.end * 16000))
                                                            let expansionPrevious = regions[..<index].map(\.end).max() ?? 0
                                                            let expansionNext = index + 1 < regions.count ? regions[index + 1].start : duration
                                                            if let expanded = SpeechCoverage.safeExpansion(region: bounds, base: rLower..<rUpper,
                                                                previousEnd: max(0, Int(expansionPrevious * 16000)), nextStart: min(samples.count, Int(expansionNext * 16000)),
                                                                sampleCount: samples.count, maximumPadding: 8000) {
                                                                expandedRange = (work.readRange.lowerBound + expanded.lowerBound)..<(work.readRange.lowerBound + expanded.upperBound)
                                                            } else { expandedRange = nil }
                                                        } else { expandedRange = nil }
                                                        var embedding = region.embedding
                                                        var embeddingDuration = region.embeddingDuration
                                                        var mixed = region.speakerEvidenceIsMixed
                                                        if let embRange = region.embeddingRange, let extractor {
                                                            let input = SpeakerEmbeddingInput(range: embRange, exclusions: region.embeddingExclusions)
                                                            mixed = input.hasSustainedOverlap(sampleCount: samples.count, sampleRate: embSampleRate)
                                                            if let excerpt = input.cleanRange(sampleCount: samples.count,
                                                                minimumSamples: SpeakerEmbeddingExtractor.minimumSamples, maximumSamples: embSampleRate * 8),
                                                               let vector = extractor.vector(Array(samples[excerpt])) {
                                                                embedding = vector
                                                                embeddingDuration = Double(excerpt.count) / Double(embSampleRate)
                                                            }
                                                        }
                                                        let recGap: Range<Double>? = region.recoveryRange.map { gap in
                                                            (start + Double(gap.lowerBound) / 16000)..<(start + Double(gap.upperBound) / 16000)
                                                        }
                                                        let recEvidence: Range<Double>? = region.recoveryRange == nil ? nil
                                                            : (start + region.start)..<(start + region.end)
                                                        jobs.append(RemoteWorkerJob(
                                                            url: work.url, track: work.track, offset: work.offset, isMic: isMic,
                                                            windowStartSample: work.readRange.lowerBound, windowSampleCount: samples.count,
                                                            sampleLower: work.readRange.lowerBound + rLower, sampleUpper: work.readRange.lowerBound + rUpper,
                                                            speechStart: region.start - Double(rLower) / 16000,
                                                            speech: speechRange, duration: region.end - region.start,
                                                            recoveredSpeech: region.recoveredSpeech,
                                                            recoveredGap: recGap, recoveredEvidence: recEvidence,
                                                            expandedRange: expandedRange,
                                                            embedding: embedding, embeddingDuration: embeddingDuration,
                                                            speakerEvidenceIsMixed: mixed,
                                                            pendingEmbeddingRange: nil,
                                                            pendingEmbeddingExclusions: []
                                                        ))
                                                    }
                                                }
                                                localResults.append(RemoteWorkerRangeResult(
                                                    rangeIndex: work.rangeIndex, fileIndex: work.fileIndex, track: work.track,
                                                    url: work.url, endSample: work.readRange.upperBound,
                                                    totalSamples: work.totalSamples, endSeconds: start + duration, jobs: jobs
                                                ))
                                                let done = completedStage2.withLock { count -> Int in
                                                    count += 1
                                                    return count
                                                }
                                                let u = 0.60 + 0.40 * Double(done) / Double(stage2Count)
                                                let nextU = 0.60 + 0.40 * Double(min(done + 1, stage2Count)) / Double(stage2Count)
                                                let f = progressScale.interpolate(trackRange, unit: u)
                                                let nextF = progressScale.interpolate(trackRange, unit: nextU)
                                                reportFromSync(f, progressScale.ceiling(from: f, stepEnd: nextF, stageRange: trackRange),
                                                               L("Определяю речь и голоса"))
                                                if memoryPolicy.isConstrained {
                                                    let pressure = activePressureMonitor?.currentLevel ?? .normal
                                                    try await performance.paceClip(after: windowStarted, memoryPressure: pressure)
                                                }
                                            }
                                            return localResults
                                        }
                                    }
                                    var all: [RemoteWorkerRangeResult] = []
                                    for try await chunk in group { all.append(contentsOf: chunk) }
                                    return all
                                }
                            }
                            let allWorkerRanges = stage2Results.sorted { $0.rangeIndex < $1.rangeIndex }
                            rangePlans = allWorkerRanges.map { wr in
                                BatchRangePlan(
                                    fileIndex: wr.fileIndex, track: wr.track, url: wr.url, rangeIndex: wr.rangeIndex,
                                    endSample: wr.endSample, totalSamples: wr.totalSamples, endSeconds: wr.endSeconds,
                                    jobs: wr.jobs.map { j in
                                        let recAudio: BatchTranscriptionCheckpoint.FirstPass.RecoveredAudio? = {
                                            guard let gap = j.recoveredGap, let ev = j.recoveredEvidence else { return nil }
                                            return .init(gap: gap, evidence: ev)
                                        }()
                                        return BatchRegionJob(
                                            url: j.url, track: j.track, offset: j.offset, isMic: j.isMic,
                                            windowStartSample: j.windowStartSample, windowSampleCount: j.windowSampleCount,
                                            sampleLower: j.sampleLower, sampleUpper: j.sampleUpper,
                                            speechStart: j.speechStart, speech: j.speech, duration: j.duration,
                                            recoveredSpeech: j.recoveredSpeech, recoveredAudio: recAudio,
                                            expandedRange: j.expandedRange,
                                            embedding: j.embedding, embeddingDuration: j.embeddingDuration,
                                            speakerEvidenceIsMixed: j.speakerEvidenceIsMixed,
                                            pendingEmbeddingRange: nil,
                                            pendingEmbeddingExclusions: []
                                        )
                                    }
                                )
                            }
                        }
                        trackPlans.append(BatchTrackPlan(track: track, totalRangeCount: windows.count, ranges: rangePlans))
                        await reportUpdate(trackRange.upperBound,
                                           progressScale.ceiling(from: trackRange.upperBound, stepEnd: progressScale.preparationRange.upperBound, stageRange: progressScale.preparationRange),
                                           L("Определяю речь и голоса"), true)
                    }
                }
                activity = nil
                malloc_zone_pressure_relief(nil, 0)
                // Coherent turn grouping: merge consecutive same-speaker fragments
                // separated by a brief pause (< 1.2s) up to 22s so sentences stay
                // intact for ASR decoding without merging across speakers or overlaps.
                for tIdx in trackPlans.indices {
                    for rIdx in trackPlans[tIdx].ranges.indices {
                        let jobs = trackPlans[tIdx].ranges[rIdx].jobs
                        guard jobs.count >= 2 else { continue }
                        let inputs = jobs.map { job in
                            SpeechChunking.CoherentTurnInput(
                                start: job.speech.lowerBound, end: job.speech.upperBound,
                                isMic: job.isMic, recoveredSpeech: job.recoveredSpeech,
                                speakerEvidenceIsMixed: job.speakerEvidenceIsMixed,
                                embedding: job.embedding, embeddingDuration: job.embeddingDuration,
                                requiresSpeakerSimilarity: !job.isMic || hasSpeakerModels
                            )
                        }
                        let groups = SpeechChunking.coherentTurnGroups(inputs)
                        guard groups.count < jobs.count else { continue }
                        var merged: [BatchRegionJob] = []
                        merged.reserveCapacity(groups.count)
                        for group in groups {
                            if group.count == 1 {
                                merged.append(jobs[group[0]])
                            } else {
                                let first = jobs[group[0]]
                                let last = jobs[group[group.count - 1]]
                                let bestEmb = group.map { jobs[$0] }
                                    .filter { $0.embedding != nil }
                                    .max { ($0.embeddingDuration ?? 0) < ($1.embeddingDuration ?? 0) }
                                merged.append(BatchRegionJob(
                                    url: first.url, track: first.track, offset: first.offset, isMic: first.isMic,
                                    windowStartSample: first.windowStartSample, windowSampleCount: first.windowSampleCount,
                                    sampleLower: first.sampleLower, sampleUpper: last.sampleUpper,
                                    speechStart: first.speechStart,
                                    speech: first.speech.lowerBound..<last.speech.upperBound,
                                    duration: last.speech.upperBound - first.speech.lowerBound,
                                    recoveredSpeech: false, recoveredAudio: nil,
                                    expandedRange: nil,
                                    embedding: bestEmb?.embedding, embeddingDuration: bestEmb?.embeddingDuration,
                                    speakerEvidenceIsMixed: false,
                                    pendingEmbeddingRange: nil, pendingEmbeddingExclusions: []
                                ))
                            }
                        }
                        trackPlans[tIdx].ranges[rIdx].jobs = merged
                    }
                    // Stitch same-speaker fragments split across adjacent 45-60s window boundaries.
                    if checkpoint == nil || trackPlans[tIdx].totalRangeCount > 4 {
                        var rIdx = 0
                        while rIdx + 1 < trackPlans[tIdx].ranges.count {
                            let prevJobs = trackPlans[tIdx].ranges[rIdx].jobs
                            let nextJobs = trackPlans[tIdx].ranges[rIdx + 1].jobs
                            if let prev = prevJobs.last, let next = nextJobs.first,
                               prev.url == next.url, prev.isMic == next.isMic,
                               prev.sampleLower < next.sampleUpper,
                               next.speech.lowerBound >= prev.speech.upperBound,
                               (prevJobs.count < 2 || prevJobs[prevJobs.count - 2].speech.upperBound <= next.speech.lowerBound),
                               (nextJobs.count < 2 || nextJobs[1].speech.lowerBound >= prev.speech.upperBound) {
                                let pair = [
                                    SpeechChunking.CoherentTurnInput(
                                        start: prev.speech.lowerBound, end: prev.speech.upperBound,
                                        isMic: prev.isMic, recoveredSpeech: prev.recoveredSpeech,
                                        speakerEvidenceIsMixed: prev.speakerEvidenceIsMixed,
                                        embedding: prev.embedding, embeddingDuration: prev.embeddingDuration,
                                        requiresSpeakerSimilarity: !prev.isMic || hasSpeakerModels
                                    ),
                                    SpeechChunking.CoherentTurnInput(
                                        start: next.speech.lowerBound, end: next.speech.upperBound,
                                        isMic: next.isMic, recoveredSpeech: next.recoveredSpeech,
                                        speakerEvidenceIsMixed: next.speakerEvidenceIsMixed,
                                        embedding: next.embedding, embeddingDuration: next.embeddingDuration,
                                        requiresSpeakerSimilarity: !next.isMic || hasSpeakerModels
                                    )
                                ]
                                if SpeechChunking.coherentTurnGroups(pair, maxPause: 0.8, maxDuration: 26.0,
                                                                     minSpeakerSimilarity: 0.75).count == 1 {
                                    let bestEmb = (prev.embeddingDuration ?? 0) >= (next.embeddingDuration ?? 0)
                                        ? (prev.embedding, prev.embeddingDuration)
                                        : (next.embedding, next.embeddingDuration)
                                    let stitched = BatchRegionJob(
                                        url: prev.url, track: prev.track, offset: prev.offset, isMic: prev.isMic,
                                        windowStartSample: prev.windowStartSample,
                                        windowSampleCount: max(prev.windowSampleCount, next.sampleUpper - prev.windowStartSample),
                                        sampleLower: prev.sampleLower, sampleUpper: next.sampleUpper,
                                        speechStart: prev.speechStart,
                                        speech: prev.speech.lowerBound..<next.speech.upperBound,
                                        duration: next.speech.upperBound - prev.speech.lowerBound,
                                        recoveredSpeech: false, recoveredAudio: nil,
                                        expandedRange: nil,
                                        embedding: bestEmb.0, embeddingDuration: bestEmb.1,
                                        speakerEvidenceIsMixed: false,
                                        pendingEmbeddingRange: nil, pendingEmbeddingExclusions: []
                                    )
                                    trackPlans[tIdx].ranges[rIdx].jobs.removeLast()
                                    trackPlans[tIdx].ranges[rIdx + 1].jobs[0] = stitched
                                    trackPlans[tIdx].ranges[rIdx].stitchedWithNext = true
                                }
                            }
                            rIdx += 1
                        }
                    }
                }
                malloc_zone_pressure_relief(nil, 0)
            }

            // Phase B: Load Parakeet bf16 + GigaAM CPU (never Qwen yet).
            await reportUpdate(progressScale.modelLoadRange.lowerBound, progressScale.modelLoadRange.upperBound,
                               L("Загружаю модель в память"), true)
            let needsPrimary = checkpoint?.firstPassComplete != true
            let sequentialModels = memoryPolicy.prefersSequentialBatchModels
            model = try measureRecognition("parakeetLoad") {
                try ParakeetRecognitionSession(primaryDirectory: modelDirectory, verifierDirectory: verifierDirectory,
                                               computeDType: .bfloat16, keepPrimaryResident: false,
                                               preloadPrimary: needsPrimary && !sequentialModels,
                                               memoryPolicy: memoryPolicy)
            }
            batchRecognitionSession = ObjectIdentifier(model)
            await reportUpdate(progressScale.interpolate(progressScale.modelLoadRange, unit: 0.7),
                               progressScale.modelLoadRange.upperBound,
                               L("Загружаю модель в память"), true)
            if !russianVerification || !useRussianPipeline { russian = nil }
            else {
                // Keep GigaAM-v3 on fast greedy_search (3-3.5x faster than modified_beam_search
                // and overlaps fully with GPU Parakeet); dictionary terms and near-misses are
                // handled by SpokenVocabulary, GlossaryNearMiss and Qwen verification prompts.
                russian = try? measureRecognition("gigaLoad") {
                    try RussianSpeechRecognizer(directory: russianDirectory,
                                                numThreads: RussianSpeechRecognizer.batchThreadCount(for: performance.mode),
                                                workerCount: needsPrimary ? performance.mode.batchAcousticWorkerCount(activeProcessors: ProcessInfo.processInfo.activeProcessorCount, isConstrainedMemory: memoryPolicy.isConstrained) : 1,
                                                hotwords: [])
                }
            }
            await reportUpdate(progressScale.modelLoadRange.upperBound,
                               progressScale.ceiling(from: progressScale.modelLoadRange.upperBound,
                                                     stepEnd: progressScale.modelLoadRange.upperBound + 0.02,
                                                     stageRange: progressScale.recognitionRange),
                               L("Загружаю модель в память"), true)

            var deferredJobs: [DeferredFirstPassJob] = []
            if needsPrimary {
                struct BatchAcousticWindowPlan {
                    let url: URL
                    let jobs: [BatchRegionJob]
                    let sampleLower: Int
                    let sampleUpper: Int
                    var isMultiTurn: Bool { jobs.count > 1 }
                }
                func buildWindowPlans(for ranges: ArraySlice<BatchRangePlan>) -> [BatchAcousticWindowPlan] {
                    var windows: [BatchAcousticWindowPlan] = []
                    for range in ranges {
                        guard !range.jobs.isEmpty else { continue }
                        if range.jobs[0].isMic {
                            for job in range.jobs {
                                windows.append(BatchAcousticWindowPlan(
                                    url: job.url, jobs: [job],
                                    sampleLower: job.sampleLower, sampleUpper: job.sampleUpper
                                ))
                            }
                        } else {
                            let turns = range.jobs.map {
                                SpeechChunking.AcousticWindowTurn(
                                    sampleLower: $0.sampleLower,
                                    sampleUpper: $0.sampleUpper,
                                    speechStart: $0.speech.lowerBound,
                                    speechEnd: $0.speech.upperBound
                                )
                            }
                            for group in SpeechChunking.acousticWindows(turns) {
                                let slice = Array(range.jobs[group.indices])
                                windows.append(BatchAcousticWindowPlan(
                                    url: slice[0].url, jobs: slice,
                                    sampleLower: group.sampleLower, sampleUpper: group.sampleUpper
                                ))
                            }
                        }
                    }
                    return windows
                }
                func resolveAcousticWindows(
                    windowPlans: [BatchAcousticWindowPlan],
                    windowClips: [[Float]],
                    windowPrimaryResults: [ParakeetRecognitionSession.PrimaryTimedOutput],
                    windowAcousticOutputs: [RecognitionAcousticResult?],
                    primaryEngine: ParakeetModel
                ) async throws -> (
                    jobs: [BatchRegionJob],
                    clips: [[Float]],
                    primaryOutputs: [STTOutput],
                    acousticOutputs: [RecognitionAcousticResult?],
                    precomputedKeysToRemove: [String]
                ) {
                    var resolvedJobs: [BatchRegionJob] = []
                    var resolvedClips: [[Float]] = []
                    var resolvedPrimary: [STTOutput] = []
                    var resolvedAcoustic: [RecognitionAcousticResult?] = []
                    var precomputedKeysToRemove: [String] = []
                    let totalJobCount = windowPlans.reduce(0) { $0 + $1.jobs.count }
                    resolvedJobs.reserveCapacity(totalJobCount)
                    resolvedClips.reserveCapacity(totalJobCount)
                    resolvedPrimary.reserveCapacity(totalJobCount)
                    resolvedAcoustic.reserveCapacity(totalJobCount)
                    precomputedKeysToRemove.reserveCapacity(windowPlans.count)

                    for wIdx in windowPlans.indices {
                        try Task.checkCancellation()
                        let win = windowPlans[wIdx]
                        let windowClip = windowClips[wIdx]
                        precomputedKeysToRemove.append(AudioFingerprint(windowClip).storageKey)
                        if !win.isMultiTurn {
                            resolvedJobs.append(win.jobs[0])
                            resolvedClips.append(windowClip)
                            resolvedPrimary.append(windowPrimaryResults[wIdx].output)
                            resolvedAcoustic.append(windowAcousticOutputs[wIdx])
                            continue
                        }
                        let windowDuration = Double(windowClip.count) / 16_000.0
                        let usableWindowAcoustic: RecognitionAcousticResult?
                        if let rawWinAcoustic = windowAcousticOutputs[wIdx],
                           rawWinAcoustic.words.isEmpty && !rawWinAcoustic.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            usableWindowAcoustic = nil
                        } else {
                            usableWindowAcoustic = windowAcousticOutputs[wIdx]
                        }
                        var localTurns: [Range<Double>] = []
                        localTurns.reserveCapacity(win.jobs.count)
                        var prevEnd = 0.0
                        for job in win.jobs {
                            let rawStart = Double(job.sampleLower - win.sampleLower) / 16_000.0 + job.speechStart
                            let tStart = min(windowDuration, max(prevEnd, rawStart))
                            let tEnd = min(windowDuration, max(tStart, tStart + job.duration))
                            localTurns.append(tStart..<tEnd)
                            prevEnd = tEnd
                        }
                        let projected = RecognitionTimedWords.projectWindowToTurns(
                            turns: localTurns,
                            primaryText: windowPrimaryResults[wIdx].output.text,
                            primaryWords: windowPrimaryResults[wIdx].words,
                            acousticResult: usableWindowAcoustic,
                            windowDuration: windowDuration
                        )
                        for (k, job) in win.jobs.enumerated() {
                            try Task.checkCancellation()
                            let proj = projected[k]
                            if proj.needsIndividualFallback {
                                let reader = try trackReader(for: job.url)
                                let indivClip = reader.samples(at: Int64(job.sampleLower), count: job.sampleUpper - job.sampleLower)
                                let normIndiv = AudioClipNormalization.normalizeForRecognition(indivClip)
                                let indivPrimary: STTOutput
                                if job.isMic && job.duration <= 1.5 {
                                    indivPrimary = try await decodeShortMicrophone(primaryEngine, samples: indivClip)
                                } else {
                                    indivPrimary = measureRecognition("parakeet") { model.generate(normIndiv) }
                                }
                                let indivAcoustic: RecognitionAcousticResult?
                                if let cached = precomputedAcoustic[AudioFingerprint(indivClip)] {
                                    indivAcoustic = cached
                                } else {
                                    indivAcoustic = acousticRecognition(indivClip, using: russian, session: model, caller: "overlap-split")
                                }
                                precomputedKeysToRemove.append(AudioFingerprint(indivClip).storageKey)
                                resolvedJobs.append(job)
                                resolvedClips.append(indivClip)
                                resolvedPrimary.append(indivPrimary)
                                resolvedAcoustic.append(indivAcoustic)
                            } else {
                                let firstWordSample = win.sampleLower + Int((proj.primaryWords.first!.start * 16_000.0).rounded(.down))
                                let lastWordSample = win.sampleLower + Int((proj.primaryWords.last!.end * 16_000.0).rounded(.up))
                                let effectiveLower = max(win.sampleLower, min(job.sampleLower, firstWordSample - 4000))
                                let effectiveUpper = min(win.sampleUpper, max(job.sampleUpper, lastWordSample + 4000))
                                let sliceStart = max(0, effectiveLower - win.sampleLower)
                                let sliceEnd = min(windowClip.count, max(sliceStart, effectiveUpper - win.sampleLower))
                                let effectiveClip = Array(windowClip[sliceStart..<sliceEnd])
                                let effectiveSpeechStart = max(0, job.speechStart + Double(job.sampleLower - effectiveLower) / 16_000.0)
                                let localOffset = Double(effectiveLower - win.sampleLower) / 16_000.0
                                let effectiveDuration = Double(effectiveClip.count) / 16_000.0
                                let rebasedAcoustic: RecognitionAcousticResult?
                                if usableWindowAcoustic != nil {
                                    let rebasedWords = proj.gigaWords.map { gw in
                                        let s = min(effectiveDuration, max(0, gw.start - localOffset))
                                        let e = min(effectiveDuration, max(s, gw.end - localOffset))
                                        return RecognitionTimedWord(text: gw.text, start: s, end: e)
                                    }
                                    rebasedAcoustic = RecognitionAcousticResult(text: proj.gigaText, words: rebasedWords)
                                } else {
                                    rebasedAcoustic = nil
                                }
                                var effectiveJob = job
                                effectiveJob.sampleLower = effectiveLower
                                effectiveJob.sampleUpper = effectiveLower + effectiveClip.count
                                effectiveJob.speechStart = effectiveSpeechStart
                                resolvedJobs.append(effectiveJob)
                                resolvedClips.append(effectiveClip)
                                resolvedPrimary.append(STTOutput(text: proj.primaryText, segments: nil, language: nil))
                                resolvedAcoustic.append(rebasedAcoustic)
                            }
                        }
                    }
                    return (resolvedJobs, resolvedClips, resolvedPrimary, resolvedAcoustic, precomputedKeysToRemove)
                }
                // On constrained-memory Macs (8 GB), run Pass B1 (CPU GigaAM) completely
                // before loading GPU Parakeet so both models never coexist in unified RAM.
                if sequentialModels, let gigaModel = russian {
                    if let checkpoint {
                        for (storageKey, entry) in checkpoint.precomputedAcoustic {
                            if let key = AudioFingerprint(storageKey: storageKey) {
                                precomputedAcoustic.updateValue(entry.result, forKey: key)
                            }
                        }
                    }
                    let gigaPriority = performance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)
                    let uncommittedCap: Double? = (checkpoint != nil && committedSegmentCount == 0 && checkpoint?.rangesCompleted.isEmpty == true)
                        ? BatchProgressScale.uncommittedFirstRangeCeiling : nil

                    if model.canVerify && !firstPass.pendingFirstPassVerification.isEmpty {
                        let pendingRestore = firstPass.segments.filter {
                            firstPass.pendingFirstPassVerification.contains($0.id)
                                && firstPass.deferredInputs[$0.id] == nil && firstPass.hypotheses[$0.id] == nil
                        }
                        var pendingClips: [[Float]] = []
                        var pendingSeen: Set<AudioFingerprint> = []
                        func flushPendingAcoustic() async throws {
                            guard !pendingClips.isEmpty else { return }
                            let batchStarted = ContinuousClock.now
                            let batchToRun = pendingClips
                            pendingClips.removeAll(keepingCapacity: true)
                            let gigaCancelled = Mutex(false)
                            let gigaTask = Task.detached(priority: gigaPriority) { () -> ([RecognitionAcousticResult?], TimeInterval, Int) in
                                guard !gigaCancelled.withLock({ $0 }) else {
                                    return ([RecognitionAcousticResult?](repeating: nil, count: batchToRun.count), 0, 0)
                                }
                                let decoderClips = batchToRun.map { AudioClipNormalization.normalizeForRecognition($0) }
                                guard !gigaCancelled.withLock({ $0 }) else {
                                    return ([RecognitionAcousticResult?](repeating: nil, count: batchToRun.count), 0, 0)
                                }
                                let t0 = ProcessInfo.processInfo.systemUptime
                                let out = gigaModel.recognizeBatch(decoderClips, isCancelled: { gigaCancelled.withLock { $0 } })
                                return (out, ProcessInfo.processInfo.systemUptime - t0, batchToRun.count)
                            }
                            let (out, dt, calls) = await withTaskCancellationHandler {
                                await gigaTask.value
                            } onCancel: {
                                gigaCancelled.withLock { $0 = true }
                                gigaTask.cancel()
                            }
                            try Task.checkCancellation()
                            if performanceDiagnostics != nil && calls > 0 {
                                performanceDiagnostics?["gigaCalls", default: 0] += Double(calls)
                                performanceDiagnostics?["gigaSeconds", default: 0] += dt
                            }
                            for (rawClip, result) in zip(batchToRun, out) {
                                let key = AudioFingerprint(rawClip)
                                precomputedAcoustic.updateValue(result, forKey: key)
                                checkpoint?.recordPrecomputedAcoustic(result, forKey: key.storageKey)
                            }
                            if let checkpoint, let checkpointURL {
                                checkpoint.progress = max(checkpoint.progress, reportedProgress.withLock { $0 })
                                try await ProtectedFileRead.waitForAccess(read: {
                                    try checkpoint.save(to: checkpointURL)
                                }, onDenied: {})
                            }
                            try await pace(performance, after: batchStarted)
                        }
                        for segment in pendingRestore {
                            try Task.checkCancellation()
                            guard let (url, _) = preparedFiles.first(where: { $0.0.lastPathComponent == segment.audioFile }),
                                  let audioRange = firstPass.bounds[segment.id] else { continue }
                            let sampleLower = max(0, Int((audioRange.lowerBound * 16_000).rounded()))
                            let sampleUpper = max(sampleLower, Int((audioRange.upperBound * 16_000).rounded()))
                            guard sampleUpper > sampleLower else { continue }
                            let reader = try trackReader(for: url)
                            let rawClip = reader.samples(at: Int64(sampleLower), count: sampleUpper - sampleLower)
                            guard !rawClip.isEmpty, rawClip.count <= 16_000 * 30 else { continue }
                            let key = AudioFingerprint(rawClip)
                            if precomputedAcoustic[key] == nil, pendingSeen.insert(key).inserted {
                                pendingClips.append(rawClip)
                            }
                            if pendingClips.count >= 8 {
                                try await flushPendingAcoustic()
                            }
                        }
                        if !pendingClips.isEmpty {
                            try Task.checkCancellation()
                            try await flushPendingAcoustic()
                        }
                    }

                    let b1Start = max(reportedProgress.withLock { $0 }, progressScale.recognitionRange.lowerBound)
                    let b1Ceiling = min(uncommittedCap ?? progressScale.recognitionRange.upperBound,
                                        b1Start + max(0, progressScale.recognitionRange.upperBound - b1Start) * 0.35)
                    let b1Range = b1Start...max(b1Start, b1Ceiling)
                    let b1TotalJobs = max(1, trackPlans.reduce(0) { $0 + $1.ranges.reduce(0) { $0 + $1.jobs.count } })
                    let b1JobsDone = Mutex(0)
                    for trackPlan in trackPlans {
                        try Task.checkCancellation()
                        let limits = TranscriptionPerformance.RecognitionBatchLimits(
                            checkpointed: checkpoint != nil, totalRanges: trackPlan.totalRangeCount,
                            isConstrainedMemory: memoryPolicy.isConstrained
                        )
                        var rCursor = 0
                        while rCursor < trackPlan.ranges.count {
                            try Task.checkCancellation()
                            let groupEnd = BatchTranscriptionCheckpoint.batchEndIndex(
                                from: rCursor,
                                to: trackPlan.ranges.count,
                                limits: limits,
                                jobCount: { trackPlan.ranges[$0].jobs.count },
                                stitchedWithNext: { trackPlan.ranges[$0].stitchedWithNext }
                            )
                            let groupRanges = trackPlan.ranges[rCursor..<groupEnd]
                            let groupWindows = buildWindowPlans(for: groupRanges)
                            rCursor = groupEnd
                            guard !groupWindows.isEmpty else { continue }
                            let batchStarted = ContinuousClock.now
                            var clipsToRun: [[Float]] = []
                            var batchJobWeights: [Int] = []
                            var batchSeen: Set<AudioFingerprint> = []
                            clipsToRun.reserveCapacity(groupWindows.count)
                            batchJobWeights.reserveCapacity(groupWindows.count)
                            var skippedJobs = 0
                            for win in groupWindows {
                                let reader = try trackReader(for: win.url)
                                let rawClip = reader.samples(at: Int64(win.sampleLower), count: win.sampleUpper - win.sampleLower)
                                guard !rawClip.isEmpty else {
                                    skippedJobs += win.jobs.count
                                    continue
                                }
                                if rawClip.count > 16_000 * 30 {
                                    precomputedAcoustic.updateValue(nil, forKey: AudioFingerprint(rawClip))
                                    skippedJobs += win.jobs.count
                                    continue
                                }
                                let key = AudioFingerprint(rawClip)
                                if precomputedAcoustic[key] == nil, batchSeen.insert(key).inserted {
                                    clipsToRun.append(rawClip)
                                    batchJobWeights.append(win.jobs.count)
                                } else {
                                    skippedJobs += win.jobs.count
                                }
                            }
                            if skippedJobs > 0 {
                                let done = b1JobsDone.withLock { count -> Int in
                                    count += skippedJobs
                                    return count
                                }
                                let f = progressScale.interpolate(b1Range, unit: Double(done) / Double(b1TotalJobs))
                                let nextF = progressScale.interpolate(b1Range, unit: Double(min(done + 1, b1TotalJobs)) / Double(b1TotalJobs))
                                await reportUpdate(f, progressScale.ceiling(from: f, stepEnd: nextF,
                                                                            stageRange: progressScale.recognitionRange, cap: uncommittedCap),
                                                   Lfmt("Распознаю · %@", timecode(groupWindows.first?.jobs.first?.speech.lowerBound ?? 0)), true)
                            }
                            if !clipsToRun.isEmpty {
                                let batchClips = clipsToRun
                                let weights = batchJobWeights
                                let batchTimestamp = groupWindows.first?.jobs.first?.speech.lowerBound ?? 0
                                let gigaCancelled = Mutex(false)
                                let gigaTask = Task.detached(priority: gigaPriority) { () -> ([RecognitionAcousticResult?], TimeInterval, Int) in
                                    guard !gigaCancelled.withLock({ $0 }) else {
                                        return ([RecognitionAcousticResult?](repeating: nil, count: batchClips.count), 0, 0)
                                    }
                                    let decoderClips = batchClips.map { AudioClipNormalization.normalizeForRecognition($0) }
                                    guard !gigaCancelled.withLock({ $0 }) else {
                                        return ([RecognitionAcousticResult?](repeating: nil, count: batchClips.count), 0, 0)
                                    }
                                    let t0 = ProcessInfo.processInfo.systemUptime
                                    let out = gigaModel.recognizeBatch(decoderClips, isCancelled: { gigaCancelled.withLock { $0 } }) { clipIdx, _ in
                                        let weight = clipIdx < weights.count ? weights[clipIdx] : 1
                                        let done = b1JobsDone.withLock { count -> Int in
                                            count += weight
                                            return count
                                        }
                                        let f = progressScale.interpolate(b1Range, unit: Double(done) / Double(b1TotalJobs))
                                        let nextF = progressScale.interpolate(b1Range, unit: Double(min(done + 1, b1TotalJobs)) / Double(b1TotalJobs))
                                        reportFromSync(f, progressScale.ceiling(from: f, stepEnd: nextF,
                                                                                stageRange: progressScale.recognitionRange, cap: uncommittedCap),
                                                       Lfmt("Распознаю · %@", timecode(batchTimestamp)))
                                    }
                                    return (out, ProcessInfo.processInfo.systemUptime - t0, batchClips.count)
                                }
                                let (out, dt, calls) = await withTaskCancellationHandler {
                                    await gigaTask.value
                                } onCancel: {
                                    gigaCancelled.withLock { $0 = true }
                                    gigaTask.cancel()
                                }
                                try Task.checkCancellation()
                                if performanceDiagnostics != nil && calls > 0 {
                                    performanceDiagnostics?["gigaCalls", default: 0] += Double(calls)
                                    performanceDiagnostics?["gigaSeconds", default: 0] += dt
                                }
                                for (rawClip, result) in zip(batchClips, out) {
                                    let key = AudioFingerprint(rawClip)
                                    precomputedAcoustic.updateValue(result, forKey: key)
                                    checkpoint?.recordPrecomputedAcoustic(result, forKey: key.storageKey)
                                }
                                if let checkpoint, let checkpointURL {
                                    checkpoint.progress = max(checkpoint.progress, reportedProgress.withLock { $0 })
                                    try await ProtectedFileRead.waitForAccess(read: {
                                        try checkpoint.save(to: checkpointURL)
                                    }, onDenied: {})
                                }
                            }
                            try await pace(performance, after: batchStarted)
                        }
                    }
                    gigaModel.releaseModel()
                    malloc_zone_pressure_relief(nil, 0)
                }

                let b2Start = reportedProgress.withLock { $0 }
                let b2Range = min(b2Start, progressScale.recognitionRange.upperBound)...progressScale.recognitionRange.upperBound
                let b2TotalJobs = max(1, trackPlans.reduce(0) { $0 + $1.ranges.reduce(0) { $0 + $1.jobs.count } })
                var b2CompletedJobs = 0

                func commitFirstPassGroup(ranges: ArraySlice<BatchRangePlan>, jobs: [BatchRegionJob],
                                          clips: [[Float]], primaryOutputs: [STTOutput],
                                          acousticOutputs: [RecognitionAcousticResult?],
                                          groupEndProgress: Double,
                                          precomputedKeysToRemove: [String] = []) async throws {
                    for idx in jobs.indices {
                        try Task.checkCancellation()
                        let job = jobs[idx]
                        let clip = clips[idx]
                        let primaryOutput = primaryOutputs[idx]
                        let acoustic = acousticOutputs[idx]
                        let diag: (start: Double, track: String)? = collectDiagnostics ? (job.speech.lowerBound, job.url.lastPathComponent) : nil
                        var deferred = false
                        var scriptReading: IsolatedScriptReading?
                        let recognized = try await recognize(clip, speechStart: job.speechStart,
                            expandedSamples: nil, model: model, russian: russian, vocabulary: recognitionVocabulary,
                            language: language, englishVocabulary: englishVocabulary,
                            duration: job.duration, isMic: job.isMic, performance: performance, diagnostic: diag,
                            saveScriptReading: { scriptReading = $0 },
                            precomputedPrimary: primaryOutput, precomputedAcoustic: acoustic,
                            allowVerifier: false, onVerifierNeeded: { deferred = true })
                        guard let recognized else { continue }
                        let speaker = job.isMic ? "Я" : TranscriptSegment.unidentifiedSpeaker
                        var segment = TranscriptSegment(start: job.speech.lowerBound, end: job.speech.upperBound, speaker: speaker, text: recognized.text)
                        segment.independentRecognitionLanguage = recognized.independentLanguage
                        segment.audioFile = job.url.lastPathComponent
                        segment.embedding = job.embedding
                        segment.embeddingDuration = job.embeddingDuration
                        segment.speakerEvidenceIsMixed = job.speakerEvidenceIsMixed
                        recognized.recordEvidence(for: segment.id, in: firstPass)
                        firstPass.scriptReadings[segment.id] = scriptReading
                        firstPass.bounds[segment.id] = (Double(job.sampleLower) / 16000)..<(Double(job.sampleUpper) / 16000)
                        if let rec = job.recoveredAudio { firstPass.recoveredAudio[segment.id] = rec }
                        firstPass.segments.append(segment)
                        if deferred && model.canVerify {
                            firstPass.pendingFirstPassVerification.insert(segment.id)
                            firstPass.expandedRanges[segment.id] = job.expandedRange
                            firstPass.deferredInputs[segment.id] = .init(primaryText: primaryOutput.text, acoustic: acoustic,
                                speechStart: job.speechStart, duration: job.duration)
                            deferredJobs.append(DeferredFirstPassJob(
                                segmentID: segment.id, url: job.url,
                                sampleLower: job.sampleLower, sampleUpper: job.sampleUpper,
                                expandedRange: job.expandedRange, speechStart: job.speechStart,
                                duration: job.duration, isMic: job.isMic,
                                primaryOutput: primaryOutput, acoustic: acoustic, diagnostic: diag
                            ))
                        }
                    }
                    if memoryPolicy.isConstrained {
                        Memory.clearCache()
                    }
                    if let lastRange = ranges.last {
                        let recognitionProgress = groupEndProgress
                        if let checkpoint, let checkpointURL {
                            let firstRange = checkpoint.rangesCompleted.isEmpty
                            checkpoint.rangesCompleted[lastRange.track] = lastRange.rangeIndex + 1
                            checkpoint.progress = max(checkpoint.progress, recognitionProgress)
                            if !checkpoint.precomputedAcoustic.isEmpty {
                                let keys = precomputedKeysToRemove.isEmpty
                                    ? clips.map { AudioFingerprint($0).storageKey }
                                    : precomputedKeysToRemove
                                checkpoint.removePrecomputedAcoustic(forKeys: keys)
                            }
                            committedSegmentCount = firstPass.segments.count
                            try await ProtectedFileRead.waitForAccess(read: {
                                try checkpoint.save(to: checkpointURL, force: firstRange)
                            }, onDenied: {})
                        }
                        let nextCeiling = progressScale.ceiling(from: recognitionProgress, stepEnd: recognitionProgress + 0.02,
                                                                stageRange: progressScale.recognitionRange)
                        await reportUpdate(recognitionProgress, nextCeiling, Lfmt("Распознаю · %@", timecode(lastRange.endSeconds)), true)
                    }
                }

                if sequentialModels {
                    for trackPlan in trackPlans {
                        try Task.checkCancellation()
                        // Keep the acoustic workers fed while preserving per-range
                        // commits on short checkpointed runs.
                        let limits = TranscriptionPerformance.RecognitionBatchLimits(
                            checkpointed: checkpoint != nil, totalRanges: trackPlan.totalRangeCount,
                            isConstrainedMemory: memoryPolicy.isConstrained
                        )
                        var rCursor = 0
                        while rCursor < trackPlan.ranges.count {
                            try Task.checkCancellation()
                            let groupEnd = BatchTranscriptionCheckpoint.batchEndIndex(
                                from: rCursor,
                                to: trackPlan.ranges.count,
                                limits: limits,
                                jobCount: { trackPlan.ranges[$0].jobs.count },
                                stitchedWithNext: { trackPlan.ranges[$0].stitchedWithNext }
                            )
                            let groupRanges = trackPlan.ranges[rCursor..<groupEnd]
                            let groupJobs = groupRanges.flatMap(\.jobs)
                            let groupWindows = buildWindowPlans(for: groupRanges)
                            rCursor = groupEnd

                            let groupStartProgress = reportedProgress.withLock { $0 }
                            let groupEndProgress: Double = {
                                if russian != nil {
                                    b2CompletedJobs += groupJobs.count
                                    return progressScale.interpolate(b2Range, unit: Double(b2CompletedJobs) / Double(b2TotalJobs))
                                }
                                guard let lastRange = groupRanges.last else { return groupStartProgress }
                                let fraction = (Double(lastRange.fileIndex) + Double(lastRange.endSample) / Double(max(1, lastRange.totalSamples))) / Double(max(1, preparedFiles.count))
                                return progressScale.interpolate(progressScale.recognitionRange, unit: fraction)
                            }()
                            // Before the very first checkpointed range commits to disk, keep uncommitted
                            // intra-group progress below the stop-resume threshold so cancelling early
                            // never discards an already-past-halfway visual fraction.
                            let uncommittedCap: Double? = (checkpoint != nil && committedSegmentCount == 0 && checkpoint?.rangesCompleted.isEmpty == true)
                                ? BatchProgressScale.uncommittedFirstRangeCeiling : nil

                            if !groupWindows.isEmpty {
                                let batchStarted = ContinuousClock.now
                                var windowClips: [[Float]] = []
                                windowClips.reserveCapacity(groupWindows.count)
                                for win in groupWindows {
                                    let reader = try trackReader(for: win.url)
                                    windowClips.append(reader.samples(at: Int64(win.sampleLower), count: win.sampleUpper - win.sampleLower))
                                }
                                let totalBatchUnits = groupJobs.count
                                let batchUnitsDone = Mutex(0)
                                let batchSpan = max(0, groupEndProgress - groupStartProgress)
                                let batchStartCaption = Lfmt("Распознаю · %@", timecode(groupJobs.first?.speech.lowerBound ?? 0))
                                let initialUnitFraction = min(uncommittedCap ?? 1, groupStartProgress)
                                let initialStepEnd = min(uncommittedCap ?? 1, groupStartProgress + batchSpan / Double(max(1, totalBatchUnits)))
                                await reportUpdate(initialUnitFraction,
                                                   progressScale.ceiling(from: initialUnitFraction, stepEnd: initialStepEnd,
                                                                         stageRange: progressScale.recognitionRange, cap: uncommittedCap),
                                                   batchStartCaption, true)
                                var windowPrimaryResults = [ParakeetRecognitionSession.PrimaryTimedOutput](
                                    repeating: .init(output: STTOutput(text: "", segments: nil, language: nil), words: []),
                                    count: groupWindows.count
                                )
                                let primaryEngine: ParakeetModel
                                if !model.isPrimaryLoaded {
                                    primaryEngine = try measureRecognition("parakeetLoad") {
                                        try model.primaryModel()
                                    }
                                } else {
                                    primaryEngine = try model.primaryModel()
                                }
                                for wIdx in groupWindows.indices {
                                    try Task.checkCancellation()
                                    let clipStarted = ContinuousClock.now
                                    let win = groupWindows[wIdx]
                                    let clip = windowClips[wIdx]
                                    if !win.isMultiTurn, let job = win.jobs.first, job.isMic && job.duration <= 1.5 {
                                        let out = try await decodeShortMicrophone(primaryEngine, samples: clip)
                                        windowPrimaryResults[wIdx] = .init(output: out, words: [])
                                    } else if win.isMultiTurn {
                                        let decoderSamples = AudioClipNormalization.normalizeForRecognition(clip)
                                        windowPrimaryResults[wIdx] = measureRecognition("parakeet") { model.generateTimed(decoderSamples) }
                                    } else {
                                        let decoderSamples = AudioClipNormalization.normalizeForRecognition(clip)
                                        let out = measureRecognition("parakeet") { model.generate(decoderSamples) }
                                        windowPrimaryResults[wIdx] = .init(output: out, words: [])
                                    }
                                    drainMemoryPressureCacheFlush()
                                    try await paceClip(performance, after: clipStarted)
                                    let done = batchUnitsDone.withLock { count -> Int in
                                        count += win.jobs.count
                                        return count
                                    }
                                    let raw = groupStartProgress + batchSpan * Double(done) / Double(max(1, totalBatchUnits))
                                    let nextRaw = groupStartProgress + batchSpan * Double(min(done + 1, totalBatchUnits)) / Double(max(1, totalBatchUnits))
                                    let clamped = min(uncommittedCap ?? 1, raw)
                                    let nextClamped = min(uncommittedCap ?? 1, nextRaw)
                                    let endSpeech = win.jobs.last?.speech.upperBound ?? 0
                                    await reportUpdate(clamped,
                                                       progressScale.ceiling(from: clamped, stepEnd: nextClamped,
                                                                             stageRange: progressScale.recognitionRange, cap: uncommittedCap),
                                                       Lfmt("Распознаю · %@", timecode(endSpeech)), true)
                                }
                                try Task.checkCancellation()
                                let windowAcousticOutputs = windowClips.map { precomputedAcoustic[AudioFingerprint($0)] ?? nil }
                                let resolved = try await resolveAcousticWindows(
                                    windowPlans: groupWindows,
                                    windowClips: windowClips,
                                    windowPrimaryResults: windowPrimaryResults,
                                    windowAcousticOutputs: windowAcousticOutputs,
                                    primaryEngine: primaryEngine
                                )
                                try await commitFirstPassGroup(ranges: groupRanges, jobs: resolved.jobs, clips: resolved.clips,
                                                               primaryOutputs: resolved.primaryOutputs, acousticOutputs: resolved.acousticOutputs,
                                                               groupEndProgress: groupEndProgress,
                                                               precomputedKeysToRemove: resolved.precomputedKeysToRemove)
                                try await pace(performance, after: batchStarted)
                            } else {
                                try await commitFirstPassGroup(ranges: groupRanges, jobs: [], clips: [],
                                                               primaryOutputs: [], acousticOutputs: [],
                                                               groupEndProgress: groupEndProgress)
                            }
                        }
                        checkpoint?.completedTracks.insert(trackPlan.track)
                    }
                } else {
                    struct ActiveGroupPlan {
                        let track: String
                        let ranges: ArraySlice<BatchRangePlan>
                        let jobs: [BatchRegionJob]
                        let windows: [BatchAcousticWindowPlan]
                        let completesTrack: Bool
                    }
                    struct PreparedGroupAudio {
                        let plan: ActiveGroupPlan
                        let windowClips: [[Float]]
                        let windowNormalizedClips: [[Float]]
                    }
                    struct PrefetchedGroupPrimary {
                        let audio: PreparedGroupAudio
                        let primaryResults: [ParakeetRecognitionSession.PrimaryTimedOutput]
                    }

                    var activeGroups: [ActiveGroupPlan] = []
                    for trackPlan in trackPlans {
                        if trackPlan.ranges.isEmpty {
                            checkpoint?.completedTracks.insert(trackPlan.track)
                            continue
                        }
                        let limits = TranscriptionPerformance.RecognitionBatchLimits(
                            checkpointed: checkpoint != nil, totalRanges: trackPlan.totalRangeCount,
                            isConstrainedMemory: memoryPolicy.isConstrained
                        )
                        var rCursor = 0
                        while rCursor < trackPlan.ranges.count {
                            let groupEnd = BatchTranscriptionCheckpoint.batchEndIndex(
                                from: rCursor,
                                to: trackPlan.ranges.count,
                                limits: limits,
                                jobCount: { trackPlan.ranges[$0].jobs.count },
                                stitchedWithNext: { trackPlan.ranges[$0].stitchedWithNext }
                            )
                            let groupRanges = trackPlan.ranges[rCursor..<groupEnd]
                            let groupJobs = groupRanges.flatMap(\.jobs)
                            let groupWindows = buildWindowPlans(for: groupRanges)
                            rCursor = groupEnd
                            activeGroups.append(ActiveGroupPlan(
                                track: trackPlan.track,
                                ranges: groupRanges,
                                jobs: groupJobs,
                                windows: groupWindows,
                                completesTrack: rCursor == trackPlan.ranges.count
                            ))
                        }
                    }

                    func prepareGroupAudio(_ plan: ActiveGroupPlan) throws -> PreparedGroupAudio {
                        try Task.checkCancellation()
                        var clips: [[Float]] = []
                        clips.reserveCapacity(plan.windows.count)
                        for win in plan.windows {
                            let reader = try trackReader(for: win.url)
                            clips.append(reader.samples(at: Int64(win.sampleLower), count: win.sampleUpper - win.sampleLower))
                        }
                        let normalizedClips = clips.map { AudioClipNormalization.normalizeForRecognition($0) }
                        return PreparedGroupAudio(plan: plan, windowClips: clips, windowNormalizedClips: normalizedClips)
                    }

                    func runParakeetPrimary(for audio: PreparedGroupAudio,
                                            onProgress: ((Int, Double) async -> Void)?) async throws -> [ParakeetRecognitionSession.PrimaryTimedOutput] {
                        guard !audio.plan.windows.isEmpty else { return [] }
                        var outputs = [ParakeetRecognitionSession.PrimaryTimedOutput](
                            repeating: .init(output: STTOutput(text: "", segments: nil, language: nil), words: []),
                            count: audio.plan.windows.count
                        )
                        let primaryEngine: ParakeetModel
                        if !model.isPrimaryLoaded {
                            primaryEngine = try measureRecognition("parakeetLoad") {
                                try model.primaryModel()
                            }
                        } else {
                            primaryEngine = try model.primaryModel()
                        }
                        var shortMicIndices: [Int] = []
                        var batchableIndices: [Int] = []
                        shortMicIndices.reserveCapacity(audio.plan.windows.count)
                        batchableIndices.reserveCapacity(audio.plan.windows.count)
                        for wIdx in audio.plan.windows.indices {
                            let win = audio.plan.windows[wIdx]
                            if !win.isMultiTurn, let job = win.jobs.first, job.isMic && job.duration <= 1.5 {
                                shortMicIndices.append(wIdx)
                            } else {
                                batchableIndices.append(wIdx)
                            }
                        }
                        for wIdx in shortMicIndices {
                            try Task.checkCancellation()
                            let clipStarted = ContinuousClock.now
                            let out = try await decodeShortMicrophone(primaryEngine, samples: audio.windowClips[wIdx])
                            outputs[wIdx] = .init(output: out, words: [])
                            if memoryPolicy.isConstrained {
                                drainMemoryPressureCacheFlush()
                                try await paceClip(performance, after: clipStarted)
                            }
                            let win = audio.plan.windows[wIdx]
                            await onProgress?(win.jobs.count, win.jobs.last?.speech.upperBound ?? 0)
                        }
                        for wIdx in batchableIndices {
                            try Task.checkCancellation()
                            let clipStarted = ContinuousClock.now
                            let win = audio.plan.windows[wIdx]
                            if win.isMultiTurn {
                                outputs[wIdx] = measureRecognition("parakeet") { model.generateTimed(audio.windowNormalizedClips[wIdx]) }
                            } else {
                                let out = measureRecognition("parakeet") { model.generate(audio.windowNormalizedClips[wIdx]) }
                                outputs[wIdx] = .init(output: out, words: [])
                            }
                            if memoryPolicy.isConstrained {
                                drainMemoryPressureCacheFlush()
                                try await paceClip(performance, after: clipStarted)
                            }
                            await onProgress?(win.jobs.count, win.jobs.last?.speech.upperBound ?? 0)
                        }
                        return outputs
                    }

                    var prefetchedNext: PrefetchedGroupPrimary?
                    var activeGigaTask: Task<([RecognitionAcousticResult?], TimeInterval, Int), Never>?
                    var activeGigaCancel: (@Sendable () -> Void)?
                    do {
                        for gIndex in activeGroups.indices {
                            try Task.checkCancellation()
                            let plan = activeGroups[gIndex]
                            let currentAudio: PreparedGroupAudio
                            let prefetchedOutputs: [ParakeetRecognitionSession.PrimaryTimedOutput]?
                            if let pre = prefetchedNext {
                                prefetchedNext = nil
                                currentAudio = pre.audio
                                prefetchedOutputs = pre.primaryResults
                            } else {
                                currentAudio = try prepareGroupAudio(plan)
                                prefetchedOutputs = nil
                            }
                            let primaryAlreadyRan = prefetchedOutputs != nil

                            let groupStartProgress = reportedProgress.withLock { $0 }
                            let groupEndProgress: Double = {
                                guard let lastRange = plan.ranges.last else { return groupStartProgress }
                                let fraction = (Double(lastRange.fileIndex) + Double(lastRange.endSample) / Double(max(1, lastRange.totalSamples))) / Double(max(1, preparedFiles.count))
                                return progressScale.interpolate(progressScale.recognitionRange, unit: fraction)
                            }()
                            let uncommittedCap: Double? = (checkpoint != nil && committedSegmentCount == 0 && checkpoint?.rangesCompleted.isEmpty == true)
                                ? BatchProgressScale.uncommittedFirstRangeCeiling : nil

                            if !plan.windows.isEmpty {
                                let batchStarted = ContinuousClock.now
                                let gigaClips = currentAudio.windowNormalizedClips
                                let gigaWeights = plan.windows.map(\.jobs.count)
                                let gigaModel = russian
                                let gigaPriority = performance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)
                                let totalBatchUnits = plan.jobs.count * (gigaModel == nil ? 1 : 2)
                                let initialDone = primaryAlreadyRan ? plan.jobs.count : 0
                                let batchUnitsDone = Mutex(initialDone)
                                let batchLatestTime = Mutex(primaryAlreadyRan ? (plan.jobs.last?.speech.upperBound ?? 0) : (plan.jobs.first?.speech.lowerBound ?? 0))
                                let batchSpan = max(0, groupEndProgress - groupStartProgress)
                                let initialRaw = groupStartProgress + batchSpan * Double(initialDone) / Double(max(1, totalBatchUnits))
                                let initialNextRaw = groupStartProgress + batchSpan * Double(min(initialDone + 1, totalBatchUnits)) / Double(max(1, totalBatchUnits))
                                let initialUnitFraction = min(uncommittedCap ?? 1, initialRaw)
                                let initialStepEnd = min(uncommittedCap ?? 1, initialNextRaw)
                                await reportUpdate(initialUnitFraction,
                                                   progressScale.ceiling(from: initialUnitFraction, stepEnd: initialStepEnd,
                                                                         stageRange: progressScale.recognitionRange, cap: uncommittedCap),
                                                   Lfmt("Распознаю · %@", timecode(batchLatestTime.withLock { $0 })), true)

                                let gigaCancelled = Mutex(false)
                                let gigaTask = Task.detached(priority: gigaPriority) { () -> ([RecognitionAcousticResult?], TimeInterval, Int) in
                                    guard let gigaModel, !gigaCancelled.withLock({ $0 }) else {
                                        return ([RecognitionAcousticResult?](repeating: nil, count: gigaClips.count), 0, 0)
                                    }
                                    let t0 = ProcessInfo.processInfo.systemUptime
                                    let out = gigaModel.recognizeBatch(gigaClips, isCancelled: { gigaCancelled.withLock { $0 } }) { clipIdx, _ in
                                        let weight = clipIdx < gigaWeights.count ? gigaWeights[clipIdx] : 1
                                        let done = batchUnitsDone.withLock { count -> Int in
                                            count += weight
                                            return count
                                        }
                                        let raw = groupStartProgress + batchSpan * Double(done) / Double(max(1, totalBatchUnits))
                                        let nextRaw = groupStartProgress + batchSpan * Double(min(done + 1, totalBatchUnits)) / Double(max(1, totalBatchUnits))
                                        let clamped = min(uncommittedCap ?? 1, raw)
                                        let nextClamped = min(uncommittedCap ?? 1, nextRaw)
                                        let ts = batchLatestTime.withLock { $0 }
                                        reportFromSync(clamped,
                                                       progressScale.ceiling(from: clamped, stepEnd: nextClamped,
                                                                             stageRange: progressScale.recognitionRange, cap: uncommittedCap),
                                                       Lfmt("Распознаю · %@", timecode(ts)))
                                    }
                                    let dt = ProcessInfo.processInfo.systemUptime - t0
                                    let calls = gigaClips.filter { !$0.isEmpty && $0.count <= 16_000 * 30 }.count
                                    return (out, dt, calls)
                                }
                                activeGigaTask = gigaTask
                                activeGigaCancel = { gigaCancelled.withLock { $0 = true } }

                                let primaryResults: [ParakeetRecognitionSession.PrimaryTimedOutput]
                                if let prefetchedOutputs {
                                    primaryResults = prefetchedOutputs
                                } else {
                                    primaryResults = try await runParakeetPrimary(for: currentAudio) { completedCount, maxSpeechEnd in
                                        let done = batchUnitsDone.withLock { count -> Int in
                                            count += completedCount
                                            return count
                                        }
                                        batchLatestTime.withLock { latest in
                                            latest = max(latest, maxSpeechEnd)
                                        }
                                        let raw = groupStartProgress + batchSpan * Double(done) / Double(max(1, totalBatchUnits))
                                        let nextRaw = groupStartProgress + batchSpan * Double(min(done + 1, totalBatchUnits)) / Double(max(1, totalBatchUnits))
                                        let clamped = min(uncommittedCap ?? 1, raw)
                                        let nextClamped = min(uncommittedCap ?? 1, nextRaw)
                                        await reportUpdate(clamped,
                                                           progressScale.ceiling(from: clamped, stepEnd: nextClamped,
                                                                                 stageRange: progressScale.recognitionRange, cap: uncommittedCap),
                                                           Lfmt("Распознаю · %@", timecode(maxSpeechEnd)), true)
                                    }
                                }

                                // Overlap next group's Parakeet GPU pass with this group's remaining CPU GigaAM pass.
                                if gIndex + 1 < activeGroups.count, !Task.isCancelled {
                                    let nextPlan = activeGroups[gIndex + 1]
                                    let nextAudio = try prepareGroupAudio(nextPlan)
                                    let nextPrimary = try await runParakeetPrimary(for: nextAudio, onProgress: nil)
                                    prefetchedNext = PrefetchedGroupPrimary(audio: nextAudio, primaryResults: nextPrimary)
                                }

                                let (windowAcousticOutputs, gigaSeconds, gigaCalls) = await withTaskCancellationHandler {
                                    await gigaTask.value
                                } onCancel: {
                                    gigaCancelled.withLock { $0 = true }
                                    gigaTask.cancel()
                                }
                                activeGigaTask = nil
                                activeGigaCancel = nil
                                try Task.checkCancellation()
                                if performanceDiagnostics != nil && gigaCalls > 0 {
                                    performanceDiagnostics?["gigaCalls", default: 0] += Double(gigaCalls)
                                    performanceDiagnostics?["gigaSeconds", default: 0] += gigaSeconds
                                }

                                let primaryEngine = try model.primaryModel()
                                let resolved = try await resolveAcousticWindows(
                                    windowPlans: plan.windows,
                                    windowClips: currentAudio.windowClips,
                                    windowPrimaryResults: primaryResults,
                                    windowAcousticOutputs: windowAcousticOutputs,
                                    primaryEngine: primaryEngine
                                )
                                try await commitFirstPassGroup(ranges: plan.ranges, jobs: resolved.jobs, clips: resolved.clips,
                                                               primaryOutputs: resolved.primaryOutputs, acousticOutputs: resolved.acousticOutputs,
                                                               groupEndProgress: groupEndProgress,
                                                               precomputedKeysToRemove: resolved.precomputedKeysToRemove)
                                try await pace(performance, after: batchStarted)
                            } else {
                                try await commitFirstPassGroup(ranges: plan.ranges, jobs: [], clips: [],
                                                               primaryOutputs: [], acousticOutputs: [],
                                                               groupEndProgress: groupEndProgress)
                            }

                            if plan.completesTrack {
                                checkpoint?.completedTracks.insert(plan.track)
                            }
                        }
                    } catch {
                        activeGigaCancel?()
                        activeGigaTask?.cancel()
                        _ = await activeGigaTask?.value
                        throw error
                    }
                }

                // Earlier ranges always precede the newly recognized ranges. Walk the stored
                // segments in insertion order so context sees the same earlier edits on resume.
                if model.canVerify && !firstPass.pendingFirstPassVerification.isEmpty {
                    let existingDeferred = Set(deferredJobs.map(\.segmentID))
                    let pendingRestore = firstPass.segments.filter {
                        firstPass.pendingFirstPassVerification.contains($0.id) && !existingDeferred.contains($0.id)
                    }
                    var restoredJobs: [DeferredFirstPassJob] = []
                    for (restoreOffset, segment) in pendingRestore.enumerated() {
                        try Task.checkCancellation()
                        let u = Double(restoreOffset) / Double(max(1, pendingRestore.count)) * 0.35
                        let nextU = Double(restoreOffset + 1) / Double(max(1, pendingRestore.count)) * 0.35
                        let f = progressScale.interpolate(progressScale.verificationPrepRange, unit: u)
                        let nextF = progressScale.interpolate(progressScale.verificationPrepRange, unit: nextU)
                        await reportUpdate(f, progressScale.ceiling(from: f, stepEnd: nextF, stageRange: progressScale.verificationPrepRange),
                                           L("Подготавливаю проверку"), true)
                        guard let (url, offset) = preparedFiles.first(where: { $0.0.lastPathComponent == segment.audioFile }),
                              let audioRange = firstPass.bounds[segment.id] else { continue }
                        let sampleLower = max(0, Int((audioRange.lowerBound * 16_000).rounded()))
                        let sampleUpper = max(sampleLower, Int((audioRange.upperBound * 16_000).rounded()))
                        guard sampleUpper > sampleLower else { continue }
                        let savedInput = firstPass.deferredInputs[segment.id]
                        let duration = savedInput?.duration ?? (segment.end - segment.start)
                        let isMic = segment.audioFile?.contains("-mic.") == true
                        let primaryOutput: STTOutput
                        let acoustic: RecognitionAcousticResult?
                        if let savedInput {
                            // C1 uses only the primary text. Preserve a nil acoustic result and
                            // the original floating-point times at recognition thresholds.
                            primaryOutput = STTOutput(text: savedInput.primaryText, segments: nil, language: nil)
                            acoustic = savedInput.acoustic
                        } else {
                            let reader = try trackReader(for: url)
                            let clip = reader.samples(at: Int64(sampleLower), count: sampleUpper - sampleLower)
                            guard !clip.isEmpty else { continue }
                            let clipStarted = ContinuousClock.now
                            if isMic && duration <= 1.5 {
                                primaryOutput = try await decodeShortMicrophone(try model.primaryModel(), samples: clip)
                            } else {
                                let decoderSamples = AudioClipNormalization.normalizeForRecognition(clip)
                                primaryOutput = measureRecognition("parakeet") { model.generate(decoderSamples) }
                            }
                            if memoryPolicy.isConstrained {
                                drainMemoryPressureCacheFlush()
                                try await paceClip(performance, after: clipStarted)
                            }
                            if sequentialModels {
                                acoustic = firstPass.hypotheses[segment.id] ?? precomputedAcoustic[AudioFingerprint(clip)] ?? nil
                            } else {
                                acoustic = firstPass.hypotheses[segment.id] ?? acousticRecognition(clip, using: russian, session: model, caller: "first-pass-deferred")
                            }
                        }
                        let diag: (start: Double, track: String)? = collectDiagnostics ? (segment.start, url.lastPathComponent) : nil
                        restoredJobs.append(DeferredFirstPassJob(
                            segmentID: segment.id, url: url,
                            sampleLower: sampleLower, sampleUpper: sampleUpper,
                            expandedRange: firstPass.expandedRanges[segment.id],
                            speechStart: savedInput?.speechStart ?? max(0, (segment.start - offset) - audioRange.lowerBound),
                            duration: duration, isMic: isMic,
                            primaryOutput: primaryOutput, acoustic: acoustic, diagnostic: diag
                        ))
                    }
                    if !restoredJobs.isEmpty {
                        deferredJobs = restoredJobs + deferredJobs
                    }
                }

                // Skip Phase B prep and Phase C verifier calls for phantom nested remote
                // microsegments whose audio is >= 85% covered by an already-clean parent turn.
                let preFilterPhantomIDs = RecognitionOverlapFilter.phaseBPhantomSegmentIDs(in: firstPass.segments)
                if !preFilterPhantomIDs.isEmpty {
                    firstPass.removeSegments(withIDs: preFilterPhantomIDs)
                    deferredJobs.removeAll { preFilterPhantomIDs.contains($0.segmentID) }
                    committedSegmentCount = firstPass.segments.count
                    if let checkpoint, let checkpointURL {
                        try await ProtectedFileRead.waitForAccess(read: {
                            try checkpoint.save(to: checkpointURL, force: true)
                        }, onDenied: {})
                    }
                }

                // Precompute targeted secondary Parakeet (GPU) and GigaAM (CPU) clips in
                // parallel while both Phase B models are resident, avoiding filler churn
                // and Phase C reloads of GigaAM/Parakeet on top of Qwen3-ASR.
                var primaryQueue: [[Float]] = []
                var primarySeen: Set<AudioFingerprint> = []
                var acousticQueue: [[Float]] = []
                var acousticSeen: Set<AudioFingerprint> = []
                var foreignEndingCandidates: [(formatted: String, core: [Float])] = []
                func enqueuePrimary(_ clip: [Float]) {
                    guard !clip.isEmpty else { return }
                    let key = AudioFingerprint(clip)
                    if precomputedPrimary[key] == nil, primarySeen.insert(key).inserted {
                        primaryQueue.append(clip)
                    }
                }
                func enqueueAcoustic(_ clip: [Float]) {
                    guard russian != nil, !clip.isEmpty, clip.count <= 16_000 * 30 else { return }
                    let key = AudioFingerprint(clip)
                    if precomputedAcoustic[key] == nil, acousticSeen.insert(key).inserted {
                        acousticQueue.append(clip)
                    }
                }

                for job in deferredJobs where useRussianPipeline {
                    try Task.checkCancellation()
                    let raw = job.primaryOutput.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let reader = try trackReader(for: job.url)
                    let fullLen = job.sampleUpper - job.sampleLower
                    let formatted = BackchannelLanguage.sourceForLanguageCheck(primary: raw, formatted: spokenVocabulary.apply(to: raw), duration: job.duration, vocabulary: recognitionVocabulary)
                    let hasFillerSpelling = formatted.utf8.contains { (65...90).contains($0) || (97...122).contains($0) }
                        && BackchannelLanguage.russianSpelling(ofFiller: formatted) != nil
                    let needsLexicalRetry = !hasFillerSpelling
                        && BackchannelLanguage.shouldRecheckLexical(formatted, duration: job.duration, vocabulary: recognitionVocabulary)
                    let needsShortScriptRetry = !hasFillerSpelling
                        && BackchannelLanguage.shouldVerifyShortScript(formatted, duration: job.duration, vocabulary: recognitionVocabulary)
                    let hasMixedWord = BackchannelLanguage.mixedWordIndex(raw, duration: job.duration, vocabulary: recognitionVocabulary) != nil
                    let needsMixedRevertRetry = hasMixedWord
                        && (BackchannelLanguage.shouldVerifyShortScript(raw, duration: job.duration, vocabulary: recognitionVocabulary)
                            || BackchannelLanguage.shouldRecheckLexical(raw, duration: job.duration, vocabulary: recognitionVocabulary))
                    if (job.isMic && job.duration <= 30 && job.expandedRange == nil
                            && (hasFillerSpelling || needsLexicalRetry || needsShortScriptRetry || needsMixedRevertRetry))
                        || BackchannelLanguage.shouldRecheck(formatted, duration: job.duration) {
                        let clip = reader.samples(at: Int64(job.sampleLower), count: fullLen)
                        enqueueAcoustic(BackchannelLanguage.retryAudio(clip))
                    }
                    if hasMixedWord {
                        if let range = SpeechCoverage.unpaddedShortTurn(
                            start: job.speechStart, duration: job.duration, sampleCount: fullLen) {
                            enqueueAcoustic(reader.samples(at: Int64(job.sampleLower + range.lowerBound), count: range.count))
                        }
                        if needsMixedRevertRetry, job.duration <= 6,
                           let range = SpeechCoverage.unpaddedTurn(
                            start: job.speechStart, duration: job.duration, sampleCount: fullLen, minimumPadding: 0),
                           range.count < fullLen {
                            enqueueAcoustic(reader.samples(at: Int64(job.sampleLower + range.lowerBound), count: range.count))
                        }
                    }
                    if RussianRecognition.isCyrillicSpeech(formatted),
                       let evidence = job.acoustic,
                       let rereads = RecognitionTrailingFragment.rereadRanges(
                        source: formatted, speechStart: job.speechStart, duration: job.duration, sampleCount: fullLen),
                       let fragment = RecognitionTrailingFragment(source: formatted, acoustic: evidence,
                            core: rereads.exact, sampleCount: fullLen),
                       RussianRecognition.preservesVocabulary(candidate: fragment.prefix, original: formatted, vocabulary: recognitionVocabulary) {
                        enqueueAcoustic(reader.samples(at: Int64(job.sampleLower + rereads.exact.lowerBound), count: rereads.exact.count))
                        if rereads.retainingLeadingAudio != rereads.exact {
                            enqueueAcoustic(reader.samples(at: Int64(job.sampleLower), count: rereads.retainingLeadingAudio.count))
                        }
                    }
                    if RussianRecognition.needsScriptSpellingCheck(raw), RussianRecognition.isCyrillicSpeech(raw) {
                        if let range = SpeechCoverage.unpaddedTurn(start: job.speechStart, duration: job.duration, sampleCount: fullLen, minimumPadding: 0),
                           range.count < fullLen {
                            let core = reader.samples(at: Int64(job.sampleLower + range.lowerBound), count: range.count)
                            enqueuePrimary(core)
                            enqueueAcoustic(core)
                        }
                    }
                    let rawWords = RussianRecognition.words(raw)
                    let words = RussianRecognition.words(formatted)
                    let shortLatinWord = (words.count == 1 && words[0].count <= 3 && words[0].utf8.allSatisfy { (97...122).contains($0) })
                        || (rawWords.count == 1 && rawWords[0].count <= 3 && rawWords[0].utf8.allSatisfy { (97...122).contains($0) })
                    if shortLatinWord, job.duration <= 6 {
                        if let range = SpeechCoverage.unpaddedTurn(start: job.speechStart, duration: job.duration, sampleCount: fullLen, minimumPadding: 0) {
                            let core = reader.samples(at: Int64(job.sampleLower + range.lowerBound), count: range.count)
                            if range.count < fullLen {
                                enqueuePrimary(core)
                                enqueueAcoustic(core)
                            }
                            let silence = [Float](repeating: 0, count: 2_880)
                            enqueuePrimary(silence + core + silence)
                        }
                    } else if job.duration <= 6,
                              BackchannelLanguage.shortMixedFragment(raw, duration: job.duration, vocabulary: recognitionVocabulary)
                                || BackchannelLanguage.shouldVerifyShortScript(formatted, duration: job.duration, vocabulary: recognitionVocabulary)
                                || BackchannelLanguage.shouldRecheckLexical(formatted, duration: job.duration, vocabulary: recognitionVocabulary) {
                        if let range = SpeechCoverage.unpaddedTurn(start: job.speechStart, duration: job.duration, sampleCount: fullLen, minimumPadding: 0),
                           range.count < fullLen {
                            enqueueAcoustic(reader.samples(at: Int64(job.sampleLower + range.lowerBound), count: range.count))
                        }
                    }
                    if RussianRecognition.formattedLatinWord(primary: raw, formatted: formatted, vocabulary: recognitionVocabulary) != nil,
                       let range = SpeechCoverage.unpaddedTurn(start: job.speechStart, duration: job.duration, sampleCount: fullLen, minimumPadding: 0),
                       range.count < fullLen {
                        enqueueAcoustic(reader.samples(at: Int64(job.sampleLower + range.lowerBound), count: range.count))
                    }
                    if job.duration <= 6,
                       BackchannelLanguage.isLatinSpeech(formatted),
                       RussianRecognition.words(formatted).count == 2,
                       let range = SpeechCoverage.unpaddedTurn(start: job.speechStart, duration: job.duration, sampleCount: fullLen, minimumPadding: 320),
                       range.count <= 2 * 16_000,
                       (BackchannelLanguage.shouldRecheckLexical(formatted, duration: Double(range.count) / 16_000, vocabulary: recognitionVocabulary)
                        || BackchannelLanguage.shouldRecheckLexical(formatted, duration: job.duration, vocabulary: recognitionVocabulary)) {
                        let core = reader.samples(at: Int64(job.sampleLower + range.lowerBound), count: range.count)
                        enqueueAcoustic(core)
                        foreignEndingCandidates.append((formatted: formatted, core: core))
                    }
                    if let expandedRange = job.expandedRange, job.duration <= 2 {
                        enqueueAcoustic(reader.samples(at: Int64(expandedRange.lowerBound), count: expandedRange.count))
                    }
                }
                let orderedPreSegments = firstPass.segments.sorted { $0.start < $1.start }
                let preSnapshot = RecognitionContext(segments: orderedPreSegments, preceding: preceding)
                let languageNeighbors = meetingLanguageNeighbors(firstPass.segments)
                for segment in firstPass.segments {
                    try Task.checkCancellation()
                    let duration = segment.end - segment.start
                    guard duration > 0, duration <= 32,
                          let (url, offset) = preparedFiles.first(where: { $0.0.lastPathComponent == segment.audioFile }) else { continue }
                    let localStart = segment.start - offset
                    let localEnd = segment.end - offset
                    if firstPass.bounds[segment.id] != nil {
                        if preSnapshot.shortReplyAnchor(for: segment, vocabulary: recognitionVocabulary) != nil,
                           let clip = try? self.contextSamples(url, start: localStart, end: localEnd) {
                            enqueueAcoustic(clip)
                        }
                        let margin = RecognitionContext.OverlappingWord.padding
                        if localStart >= margin,
                           preSnapshot.overlappingWord(for: segment, vocabulary: recognitionVocabulary) != nil,
                           let core = try? self.contextSamples(url, start: localStart, end: localEnd),
                           let padded = try? self.contextSamples(url, start: localStart - margin, end: localEnd + margin),
                           !core.isEmpty, padded.count >= core.count + Int(2 * margin * 16_000) - 2 {
                            enqueueAcoustic(core)
                            enqueueAcoustic(padded)
                        }
                    }
                    var cachedVocabulary: String?
                    var cachedExtraTerms: [String] = []
                    func segmentVocabulary() -> String {
                        if let cachedVocabulary { return cachedVocabulary }
                        let expanded = preSnapshot.contextualVocabulary(
                            for: segment, independent: firstPass.hypotheses[segment.id]?.text,
                            baseVocabulary: context, spokenVocabulary: spokenVocabulary)
                        cachedVocabulary = expanded.vocabulary
                        cachedExtraTerms = expanded.extraTerms
                        return expanded.vocabulary
                    }
                    // Match contextualRevision's plan and sample boundaries before
                    // releasing the Phase B acoustic model. Later text edits may
                    // still need an on-demand reread, but deterministic clips do not.
                    if contextualVerification, duration >= 2, let audioRange = firstPass.bounds[segment.id] {
                        let independent = firstPass.hypotheses[segment.id]?.text
                        if let independent,
                           RecognitionConsensus.hasBoundaryOnsetShape(original: segment.text, corroboration: independent),
                           let expanded = try? self.contextSamples(url, start: max(0, audioRange.lowerBound - 1.5),
                                                                  end: audioRange.upperBound + 1.5), !expanded.isEmpty {
                            enqueueAcoustic(expanded)
                        }
                        let neighbors = preSnapshot.neighbors(around: segment)
                        let normalizedIndependent = independent.map { spokenVocabulary.apply(to: $0) }
                        let safeNormalizedForPlan: String? = {
                            guard let ind = independent, let norm = normalizedIndependent,
                                  !ind.contains(where: { "«»“”\"'`/\\@".contains($0) }) else { return nil }
                            return norm
                        }()
                        _ = segmentVocabulary()
                        let retry = preSnapshot.plan(for: segment, independent: independent,
                            vocabulary: recognitionVocabulary, spokenVocabulary: spokenVocabulary, neighbors: neighbors,
                            extraTerms: cachedExtraTerms, normalizedAcoustic: safeNormalizedForPlan)
                        if let acoustic = firstPass.hypotheses[segment.id], let retry,
                           retry.hasLatinInitialismTerm || retry.hasEstablishedTerms,
                           let samples = try? self.contextSamples(url, start: audioRange.lowerBound, end: audioRange.upperBound),
                           !samples.isEmpty {
                            let acousticNormalized = normalizedIndependent ?? spokenVocabulary.apply(to: acoustic.text)
                            let focusTargets = retry.targetSpans(in: segment.text, corroboration: acousticNormalized)
                            let projected = spokenVocabulary.projectedAcoustic(acoustic, canonicalText: acousticNormalized)
                            let clipDuration = Double(samples.count) / 16_000
                            let focusWindows = RecognitionAudioFocus.windows(original: segment.text, targets: focusTargets,
                                                                             words: projected.words, duration: clipDuration)
                            var remaining = clipDuration * 0.70
                            for window in focusWindows {
                                let range = window.audioRange
                                let length = range.upperBound - range.lowerBound
                                guard length <= remaining else { break }
                                remaining -= length
                                try Task.checkCancellation()
                                let lower = max(0, min(samples.count, Int(range.lowerBound * 16_000)))
                                let upper = max(lower, min(samples.count, Int(range.upperBound * 16_000)))
                                guard upper > lower else { continue }
                                enqueueAcoustic(Array(samples[lower..<upper]))
                            }
                        }
                        let tailDiffers = independent.map {
                            RussianRecognition.words($0).suffix(3) != RussianRecognition.words(segment.text).suffix(3)
                        } ?? false
                        let retryTouchesTail = retry?.touchesTrailingWords(in: segment.text, corroboration: independent, trailingCount: 3) ?? false
                        let continuation = (retryTouchesTail || (duration >= 12 && tailDiffers))
                            ? preSnapshot.continuation(after: segment) : nil
                        if let continuation {
                            let end = min(continuation.segment.end - offset, continuation.segment.start - offset + 3.5)
                            if end > audioRange.upperBound + 0.2,
                               let expanded = try? self.contextSamples(url, start: audioRange.lowerBound, end: end) {
                                enqueueAcoustic(expanded)
                            }
                        }
                    }
                    let needsSubtitleVerification = RecognitionSubtitleCredit.needsVerification(segment.text)
                    let needsLanguageVerification = MeetingRecognitionLanguage.unmaskedParts(
                        of: segment.text, vocabulary: recognitionVocabulary) != nil
                    if needsSubtitleVerification || needsLanguageVerification {
                        if let clip = try? self.contextSamples(url, start: max(0, localStart), end: localEnd), !clip.isEmpty {
                            enqueuePrimary(clip)
                            enqueueAcoustic(clip)
                            if needsLanguageVerification, abs(Double(clip.count) / 16_000 - duration) <= 0.03,
                               let padded = paddedMeetingLanguageClip(segment, source: segment.text, url: url, offset: offset,
                                   neighbors: languageNeighbors[segment.id] ?? (nil, nil)) {
                                enqueuePrimary(padded)
                                enqueueAcoustic(padded)
                            }
                        }
                        if needsSubtitleVerification {
                            let padding = min(3.5, (30 - duration) / 2)
                            if padding > 0, let wide = try? self.contextSamples(url, start: localStart - padding, end: localEnd + padding), !wide.isEmpty {
                                enqueuePrimary(wide)
                            }
                        }
                    }
                    if ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(segment.text)
                        || RussianRecognition.needsScriptSpellingCheck(segment.text)
                        || preSnapshot.scriptRepair(for: segment, vocabulary: segmentVocabulary(),
                                                    neighbors: preSnapshot.neighbors(around: segment)) != nil {
                        if let wide = try? self.contextSamples(url, start: max(0, localStart - 4), end: localEnd + 2), !wide.isEmpty {
                            enqueuePrimary(wide)
                            enqueueAcoustic(wide)
                        }
                        if let audioRange = firstPass.bounds[segment.id],
                           let padded = try? self.contextSamples(url, start: audioRange.lowerBound, end: audioRange.upperBound),
                           let unpadded = SpeechCoverage.unpaddedTurn(start: localStart - audioRange.lowerBound,
                               duration: duration, sampleCount: padded.count, minimumPadding: 0) {
                            let exactClip = unpadded.count == padded.count ? padded : Array(padded[unpadded])
                            enqueuePrimary(exactClip)
                            enqueueAcoustic(exactClip)
                        }
                    }
                    let isMicSegment = segment.audioFile?.contains("-mic.") == true
                    let canVerifyTimedClause = !isMicSegment && segment.speakerEvidenceIsMixed != true
                        && BackchannelLanguage.shouldVerifyTimedClause(segment.text, duration: duration,
                            vocabulary: recognitionVocabulary, independentLanguage: segment.independentRecognitionLanguage)
                        && (firstPass.segments + preceding).contains(where: {
                            $0.id != segment.id
                                && ($0.audioFile == segment.audioFile
                                    || ($0.audioFile?.contains("-remote.") == true && segment.audioFile?.contains("-remote.") == true))
                                && $0.independentRecognitionLanguage != false
                                && max($0.start - segment.end, segment.start - $0.end) <= 15
                                && BackchannelLanguage.isRussianContext($0.text)
                        }) && !firstPass.segments.contains(where: {
                            $0.id != segment.id && $0.audioFile == segment.audioFile && $0.start < segment.end && segment.start < $0.end
                        })
                    if preSnapshot.timedReply(for: segment, vocabulary: recognitionVocabulary) != nil || canVerifyTimedClause {
                        if let wide = try? self.contextSamples(url, start: max(0, localStart - 3.5), end: localEnd + 3.5), !wide.isEmpty {
                            enqueuePrimary(wide)
                            enqueueAcoustic(wide)
                        }
                        if let core = try? self.contextSamples(url, start: localStart, end: localEnd), !core.isEmpty {
                            enqueuePrimary(core)
                            enqueueAcoustic(core)
                        }
                    }
                    if preSnapshot.glossaryClause(for: segment, vocabulary: segmentVocabulary()) != nil {
                        if let glossWide = try? self.contextSamples(url, start: max(0, localStart - 2), end: localEnd + 2), !glossWide.isEmpty {
                            enqueuePrimary(glossWide)
                            enqueueAcoustic(glossWide)
                        }
                    }
                }
                // Recovered neighbors share physical audio even if deferred
                // verification later changes their spelling or boundary text.
                for pair in RecognitionBoundaryRepair.adjacentPairs(orderedPreSegments) {
                    try Task.checkCancellation()
                    let left = orderedPreSegments[pair.left], right = orderedPreSegments[pair.right]
                    guard let a = firstPass.recoveredAudio[left.id], let b = firstPass.recoveredAudio[right.id], a.gap == b.gap,
                          abs(a.evidence.upperBound - b.evidence.lowerBound) < 1.0 / 16000,
                          left.audioFile == right.audioFile, let fileName = left.audioFile,
                          let url = preparedFiles.first(where: { $0.0.lastPathComponent == fileName })?.0,
                          let leftBounds = firstPass.bounds[left.id], let rightBounds = firstPass.bounds[right.id],
                          let leftHypothesis = firstPass.hypotheses[left.id], let rightHypothesis = firstPass.hypotheses[right.id],
                          leftHypothesis.words.count >= 2, rightHypothesis.words.count >= 2 else { continue }
                    let lower = max(leftBounds.lowerBound, rightBounds.lowerBound)
                    let upper = min(leftBounds.upperBound, rightBounds.upperBound)
                    guard upper > lower else { continue }
                    let union = a.gap.upperBound - a.gap.lowerBound <= 30
                        ? a.gap : leftBounds.lowerBound..<rightBounds.upperBound
                    guard union.upperBound - union.lowerBound <= 30 else { continue }
                    if let samples = try? self.contextSamples(url, start: union.lowerBound, end: union.upperBound) {
                        enqueueAcoustic(samples)
                    }
                }
                let preGigaClips = acousticQueue
                let preGigaModel = russian
                let preGigaPriority = performance.mode.taskPriority(isConstrainedMemory: memoryPolicy.isConstrained)
                let preTotalUnits = primaryQueue.count + (preGigaModel == nil ? 0 : preGigaClips.count)
                let preUnitsDone = Mutex(0)
                if preTotalUnits > 0 {
                    let prepStart = progressScale.verificationPrepRange.lowerBound
                    let prepStepEnd = progressScale.interpolate(progressScale.verificationPrepRange,
                                                                unit: 1.0 / Double(max(1, preTotalUnits)))
                    await reportUpdate(prepStart,
                                       progressScale.ceiling(from: prepStart, stepEnd: prepStepEnd,
                                                             stageRange: progressScale.verificationPrepRange),
                                       L("Подготавливаю проверку"), true)
                }
                func precomputeForeignEndingTails() async throws {
                    guard !foreignEndingCandidates.isEmpty else { return }
                    var tailClips: [[Float]] = []
                    for candidate in foreignEndingCandidates {
                        try Task.checkCancellation()
                        guard let isolated = precomputedAcoustic[AudioFingerprint(candidate.core)] ?? nil,
                              let start = BackchannelLanguage.foreignEndingCandidateStart(
                                  original: candidate.formatted, acoustic: isolated, sampleCount: candidate.core.count) else { continue }
                        let tail = Array(candidate.core[start...])
                        guard !tail.isEmpty else { continue }
                        tailClips.append(tail)
                        tailClips.append(tail + [Float](repeating: 0, count: 2_000))
                    }
                    guard !tailClips.isEmpty else { return }
                    for clip in tailClips {
                        try Task.checkCancellation()
                        guard precomputedPrimary[AudioFingerprint(clip)] == nil else { continue }
                        let clipStarted = ContinuousClock.now
                        precomputePrimary(clip, model: model)
                        if sequentialModels {
                            drainMemoryPressureCacheFlush()
                            try await paceClip(performance, after: clipStarted)
                        }
                    }
                }
                if sequentialModels {
                    let sharedPrepKeys = primarySeen.intersection(acousticSeen)
                    var normalizedSharedCache: [AudioFingerprint: [Float]] = [:]
                    for clip in primaryQueue {
                        try Task.checkCancellation()
                        let clipStarted = ContinuousClock.now
                        let key = AudioFingerprint(clip)
                        if precomputedPrimary[key] == nil {
                            let decoderSamples = AudioClipNormalization.normalizeForRecognition(clip)
                            if sharedPrepKeys.contains(key) {
                                normalizedSharedCache[key] = decoderSamples
                            }
                            precomputedPrimary[key] = measureRecognition("parakeet") { model.generate(decoderSamples).text }
                        }
                        drainMemoryPressureCacheFlush()
                        try await paceClip(performance, after: clipStarted)
                        if preTotalUnits > 0 {
                            let done = preUnitsDone.withLock { count -> Int in
                                count += 1
                                return count
                            }
                            let f = progressScale.interpolate(progressScale.verificationPrepRange,
                                                              unit: Double(done) / Double(preTotalUnits))
                            let nextF = progressScale.interpolate(progressScale.verificationPrepRange,
                                                                  unit: Double(min(done + 1, preTotalUnits)) / Double(preTotalUnits))
                            await reportUpdate(f, progressScale.ceiling(from: f, stepEnd: nextF,
                                                                        stageRange: progressScale.verificationPrepRange),
                                               L("Подготавливаю проверку"), true)
                        }
                    }
                    model.releasePrimary()
                    malloc_zone_pressure_relief(nil, 0)
                    if let preGigaModel, !preGigaClips.isEmpty {
                        for chunkStart in stride(from: 0, to: preGigaClips.count, by: 16) {
                            try Task.checkCancellation()
                            let chunkEnd = min(chunkStart + 16, preGigaClips.count)
                            let chunkClips = Array(preGigaClips[chunkStart..<chunkEnd])
                            let decoderClips = chunkClips.map { clip in
                                normalizedSharedCache.removeValue(forKey: AudioFingerprint(clip))
                                    ?? AudioClipNormalization.normalizeForRecognition(clip)
                            }
                            let chunkStarted = ContinuousClock.now
                            let chunkCancelled = Mutex(false)
                            let chunkTask = Task.detached(priority: preGigaPriority) { () -> ([RecognitionAcousticResult?], TimeInterval, Int) in
                                guard !chunkCancelled.withLock({ $0 }) else {
                                    return ([], 0, 0)
                                }
                                let t0 = ProcessInfo.processInfo.systemUptime
                                let out = preGigaModel.recognizeBatch(decoderClips, isCancelled: { chunkCancelled.withLock { $0 } }) { _, _ in
                                    guard preTotalUnits > 0 else { return }
                                    let done = preUnitsDone.withLock { count -> Int in
                                        count += 1
                                        return count
                                    }
                                    let f = progressScale.interpolate(progressScale.verificationPrepRange,
                                                                      unit: Double(done) / Double(preTotalUnits))
                                    let nextF = progressScale.interpolate(progressScale.verificationPrepRange,
                                                                          unit: Double(min(done + 1, preTotalUnits)) / Double(preTotalUnits))
                                    reportFromSync(f, progressScale.ceiling(from: f, stepEnd: nextF,
                                                                            stageRange: progressScale.verificationPrepRange),
                                                   L("Подготавливаю проверку"))
                                }
                                let dt = ProcessInfo.processInfo.systemUptime - t0
                                return (out, dt, chunkClips.count)
                            }
                            let (chunkOutputs, chunkSeconds, chunkCalls) = await withTaskCancellationHandler {
                                await chunkTask.value
                            } onCancel: {
                                chunkCancelled.withLock { $0 = true }
                                chunkTask.cancel()
                            }
                            try Task.checkCancellation()
                            if performanceDiagnostics != nil && chunkCalls > 0 {
                                performanceDiagnostics?["gigaCalls", default: 0] += Double(chunkCalls)
                                performanceDiagnostics?["gigaSeconds", default: 0] += chunkSeconds
                            }
                            for (clip, result) in zip(chunkClips, chunkOutputs) {
                                precomputedAcoustic.updateValue(result, forKey: AudioFingerprint(clip))
                            }
                            try await pace(performance, after: chunkStarted)
                        }
                    }
                    russian?.releaseModel()
                    malloc_zone_pressure_relief(nil, 0)
                    try await precomputeForeignEndingTails()
                    if model.isPrimaryLoaded {
                        model.releasePrimary()
                        malloc_zone_pressure_relief(nil, 0)
                    }
                } else {
                    var normalizedPrepCache: [AudioFingerprint: [Float]] = [:]
                    func normalizedPrepClip(_ raw: [Float]) -> [Float] {
                        let key = AudioFingerprint(raw)
                        if let cached = normalizedPrepCache[key] { return cached }
                        let normalized = AudioClipNormalization.normalizeForRecognition(raw)
                        normalizedPrepCache[key] = normalized
                        return normalized
                    }
                    let normalizedPreGigaClips = preGigaClips.map { normalizedPrepClip($0) }
                    let normalizedPrimaryClips = primaryQueue.map { normalizedPrepClip($0) }
                    normalizedPrepCache.removeAll()

                    let preGigaCancelled = Mutex(false)
                    let preGigaTask = Task.detached(priority: preGigaPriority) { () -> ([RecognitionAcousticResult?], TimeInterval, Int) in
                        guard let preGigaModel, !normalizedPreGigaClips.isEmpty, !preGigaCancelled.withLock({ $0 }) else {
                            return ([], 0, 0)
                        }
                        let t0 = ProcessInfo.processInfo.systemUptime
                        let out = preGigaModel.recognizeBatch(normalizedPreGigaClips, isCancelled: { preGigaCancelled.withLock { $0 } }) { _, _ in
                            guard preTotalUnits > 0 else { return }
                            let done = preUnitsDone.withLock { count -> Int in
                                count += 1
                                return count
                            }
                            let f = progressScale.interpolate(progressScale.verificationPrepRange,
                                                              unit: Double(done) / Double(preTotalUnits))
                            let nextF = progressScale.interpolate(progressScale.verificationPrepRange,
                                                                  unit: Double(min(done + 1, preTotalUnits)) / Double(preTotalUnits))
                            reportFromSync(f, progressScale.ceiling(from: f, stepEnd: nextF,
                                                                    stageRange: progressScale.verificationPrepRange),
                                           L("Подготавливаю проверку"))
                        }
                        let dt = ProcessInfo.processInfo.systemUptime - t0
                        return (out, dt, normalizedPreGigaClips.count)
                    }
                    do {
                        for idx in primaryQueue.indices {
                            try Task.checkCancellation()
                            let key = AudioFingerprint(primaryQueue[idx])
                            if precomputedPrimary[key] == nil {
                                let decoderSamples = normalizedPrimaryClips[idx]
                                precomputedPrimary[key] = measureRecognition("parakeet") { model.generate(decoderSamples).text }
                            }
                            if preTotalUnits > 0 {
                                let done = preUnitsDone.withLock { count -> Int in
                                    count += 1
                                    return count
                                }
                                let f = progressScale.interpolate(progressScale.verificationPrepRange,
                                                                  unit: Double(done) / Double(preTotalUnits))
                                let nextF = progressScale.interpolate(progressScale.verificationPrepRange,
                                                                      unit: Double(min(done + 1, preTotalUnits)) / Double(preTotalUnits))
                                await reportUpdate(f, progressScale.ceiling(from: f, stepEnd: nextF,
                                                                            stageRange: progressScale.verificationPrepRange),
                                                   L("Подготавливаю проверку"), true)
                            }
                        }
                    } catch {
                        preGigaCancelled.withLock { $0 = true }
                        preGigaTask.cancel()
                        _ = await preGigaTask.value
                        throw error
                    }
                    let (preAcousticOutputs, preGigaSeconds, preGigaCalls) = await withTaskCancellationHandler {
                        await preGigaTask.value
                    } onCancel: {
                        preGigaCancelled.withLock { $0 = true }
                        preGigaTask.cancel()
                    }
                    try Task.checkCancellation()
                    if performanceDiagnostics != nil && preGigaCalls > 0 {
                        performanceDiagnostics?["gigaCalls", default: 0] += Double(preGigaCalls)
                        performanceDiagnostics?["gigaSeconds", default: 0] += preGigaSeconds
                    }
                    for (clip, result) in zip(preGigaClips, preAcousticOutputs) {
                        precomputedAcoustic.updateValue(result, forKey: AudioFingerprint(clip))
                    }
                    try await precomputeForeignEndingTails()

                    // Unload Parakeet and GigaAM completely before Phase C loads Qwen3-ASR
                    // so peak unified memory stays comfortably under budget.
                    model.releasePrimary()
                    russian?.releaseModel()
                    malloc_zone_pressure_relief(nil, 0)
                }
            }

            // Phase C (Part 1): Deferred first-pass Qwen verification in freed unified memory.
            c1Diagnostics.deferredJobs = deferredJobs.count
            if !deferredJobs.isEmpty, model.canVerify {
                let verifyRange = progressScale.deferredVerifyRange
                let jobsStart = model.isVerifierLoaded ? verifyRange.lowerBound : progressScale.interpolate(verifyRange, unit: 0.10)
                if !model.isVerifierLoaded {
                    await reportUpdate(verifyRange.lowerBound, jobsStart, L("Загружаю модель проверки"), true)
                    do { _ = try await verificationModel(model, russian: russian) }
                    catch is ParakeetRecognitionSession.VerifierUnavailable {}
                }
            }
            if !deferredJobs.isEmpty, model.canVerify {
                let verifyRange = progressScale.deferredVerifyRange
                let jobsStart = max(reportedProgress.withLock { $0 }, progressScale.interpolate(verifyRange, unit: 0.10))
                let jobsRange = min(jobsStart, verifyRange.upperBound)...verifyRange.upperBound
                let totalDeferred = deferredJobs.count
                beginC1()
                defer { endC1() }
                var jobsSinceCheckpoint = 0
                var lastCheckpointSave = ContinuousClock.now
                let indexByID = Dictionary(uniqueKeysWithValues: firstPass.segments.enumerated().map { ($0.element.id, $0.offset) })
                let priorTailIndex = RecognitionContext.PreviousSameSpeakerTailIndex(segments: firstPass.segments)
                for (jobOffset, job) in deferredJobs.enumerated() {
                    try Task.checkCancellation()
                    guard let segIdx = indexByID[job.segmentID] else { continue }
                    let jobStartFraction = progressScale.interpolate(jobsRange, unit: Double(jobOffset) / Double(totalDeferred))
                    let jobEndFraction = progressScale.interpolate(jobsRange, unit: Double(jobOffset + 1) / Double(totalDeferred))
                    let jobTime = firstPass.segments[segIdx].start
                    let caption = Lfmt("Проверяю фрагмент %lld из %lld · %@", Int64(jobOffset + 1), Int64(totalDeferred), timecode(jobTime))
                    await reportUpdate(jobStartFraction,
                                       progressScale.ceiling(from: jobStartFraction, stepEnd: jobEndFraction, stageRange: verifyRange),
                                       caption, true)
                    let reader = try trackReader(for: job.url)
                    let clip = reader.samples(at: Int64(job.sampleLower), count: job.sampleUpper - job.sampleLower)
                    let expanded = job.expandedRange.map { reader.samples(at: Int64($0.lowerBound), count: $0.count) }
                    let verifyStarted = ContinuousClock.now
                    var didPaceVerify = false
                    var scriptReading: IsolatedScriptReading?
                    var promptedTerms: Set<String> = []
                    beginC1Job()
                    let recognized = try await recognize(clip, speechStart: job.speechStart,
                        expandedSamples: expanded, model: model, russian: russian, vocabulary: recognitionVocabulary,
                        language: language, englishVocabulary: englishVocabulary,
                        duration: job.duration, isMic: job.isMic, performance: performance, diagnostic: job.diagnostic,
                        saveScriptReading: { scriptReading = $0 },
                        precomputedPrimary: job.primaryOutput, precomputedAcoustic: job.acoustic,
                        allowVerifier: true, collectC1: true,
                        priorSpeakerTail: {
                            priorTailIndex.tail(before: firstPass.segments[segIdx], in: firstPass.segments)
                        },
                        onVerifyPaced: { didPaceVerify = true },
                        recordPromptedTerms: { terms in
                            promptedTerms.formUnion(terms.lazy.map { $0.lowercased() })
                        })
                    recognized?.recordEvidence(for: job.segmentID, in: firstPass)
                    firstPass.completeDeferredVerification(at: segIdx, text: recognized?.text,
                        independentLanguage: recognized?.independentLanguage,
                        scriptReading: scriptReading, verifiedPromptTerms: promptedTerms)
                    if let checkpoint {
                        checkpoint.progress = max(checkpoint.progress, jobEndFraction)
                    }
                    jobsSinceCheckpoint += 1
                    defer { finishC1Job() }
                    if !didPaceVerify {
                        try await pace(performance, after: verifyStarted, collectC1: true)
                    }
                    if let checkpoint, let checkpointURL,
                       jobsSinceCheckpoint >= 20, ContinuousClock.now - lastCheckpointSave >= .seconds(30) {
                        try await ProtectedFileRead.waitForAccess(read: {
                            try checkpoint.save(to: checkpointURL, force: true)
                        }, onDenied: {})
                        jobsSinceCheckpoint = 0
                        lastCheckpointSave = ContinuousClock.now
                    }
                    let nextJobEnd = progressScale.interpolate(jobsRange, unit: Double(min(jobOffset + 2, totalDeferred)) / Double(totalDeferred))
                    await reportUpdate(jobEndFraction,
                                       progressScale.ceiling(from: jobEndFraction, stepEnd: nextJobEnd, stageRange: verifyRange),
                                       caption, true)
                }
                firstPass.pendingFirstPassVerification.removeAll()
                Memory.clearCache()
            }
            // The final job may already have reached disk in an interrupted run.
            firstPass.finishDeferredVerification()
            committedSegmentCount = firstPass.segments.count
        }
        defer {
            if !live {
                russian?.releaseModel()
                model.releaseVerifier()
                model.releasePrimary()
            } else if memoryPolicy.isConstrained {
                russian?.releaseModel()
                liveRussian = nil
                model.releaseVerifier()
                Memory.clearCache()
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        if let checkpoint, let checkpointURL, !checkpoint.firstPassComplete {
            checkpoint.firstPassComplete = true
            checkpoint.clearPrecomputedAcoustic()
            checkpoint.progress = progressScale.firstPassCompleteFraction
            try await ProtectedFileRead.waitForAccess(read: {
                try checkpoint.save(to: checkpointURL)
            }, onDenied: {})
        }
        if case .nominal(let window, let isMic) = boundaryCheck,
           !firstPass.segments.contains(where: { $0.audioFile?.contains("-mic.") == isMic && window.confirmedSpeechThroughCut($0) }) {
            // Restore the full path before this trial can update live language history.
            return WindowPass(retry: .withLookahead)
        }
        endPerformanceInterval(firstPassTiming, kind: "firstPassTotal")
        firstPassTimingFinished = true
        var sorted = firstPass.segments.sorted { $0.start < $1.start }
        var deferredPrimaryRevisions: [DeferredContextualPrimaryRevision] = []
        if contextualVerification && useRussianPipeline {
            let contextResult = try await contextualRevisionCore(sorted, preceding: preceding,
                files: preparedFiles, bounds: firstPass.bounds, hypotheses: firstPass.hypotheses, model: model, russian: russian,
                vocabulary: recognitionVocabulary, scriptReadings: firstPass.scriptReadings,
                verifiedPromptTerms: firstPass.verifiedPromptTerms,
                performance: performance, collectDiagnostics: collectDiagnostics,
                checkpoint: checkpoint, checkpointURL: checkpointURL,
                progressScale: progressScale,
                deferFinalPrimaryBatch: !model.keepPrimaryResident,
                progress: { fraction, ceiling, description in
                    await reportUpdate(fraction, ceiling, description, true)
                })
            sorted = contextResult.segments
            deferredPrimaryRevisions = contextResult.deferredPrimary
        }
        let finalizationTiming = beginPerformanceInterval()
        defer { endPerformanceInterval(finalizationTiming, kind: "finalizationTotal") }
        let finRange = progressScale.finalizationRange
        await reportUpdate(finRange.lowerBound, finRange.upperBound, L("Завершаю проверку"), true)
        var localized: [TranscriptSegment]
        if !useRussianPipeline {
            localized = sorted.compactMap { segment in
                var revised = segment
                revised.text = EnglishRecognition.normalize(segment.text, vocabulary: englishVocabulary)
                guard !revised.text.isEmpty else { return nil }
                revised.independentRecognitionLanguage = true
                return revised
            }
            await reportUpdate(finRange.upperBound, finRange.upperBound, L("Завершаю проверку"), false)
            if !retainProcessedMicrophone, let generated {
                for i in localized.indices where localized[i].audioFile == generated.lastPathComponent {
                    localized[i].audioFile = sourceMicrophone?.lastPathComponent
                }
            }
        } else {
        if let first = sorted.first, let previous = recentLanguageSegments.first, first.start <= previous.start {
            recentLanguageSegments = []
            pendingLiveLanguage.reset()
        }
        if live {
            if let windowStart = files.map(\.1).min() {
                if windowStart <= 0.01 {
                    recentLanguageSegments = []
                    pendingLiveLanguage.reset()
                } else {
                    recentLanguageSegments.removeAll { $0.end > windowStart + 0.05 }
                    pendingLiveLanguage.prune(after: windowStart + 0.05, olderThan: windowStart - 120)
                }
            }
            if !preceding.isEmpty {
                let restored = preceding.filter(BackchannelLanguage.canRestoreLanguageAnchor)
                let existingIDs = Set(recentLanguageSegments.map(\.id))
                recentLanguageSegments.append(contentsOf: restored.filter { !existingIDs.contains($0.id) })
                recentLanguageSegments.sort { $0.start < $1.start }
            }
        }
        let languageResolved = BackchannelLanguage.resolve(sorted, evidence: firstPass,
            preceding: live ? recentLanguageSegments : [], vocabulary: recognitionVocabulary,
            allowMeetingFallback: !live)
        localized = zip(sorted, languageResolved).map { original, segment in
                var revised = segment
                if live {
                    revised.independentRecognitionLanguage = segment.independentRecognitionLanguage != false
                        && original.text == segment.text && firstPass.lexicalBackchannels[segment.id] == nil
                        && !firstPass.uncertainShortLanguage.contains(segment.id)
                }
                revised.text = TranscriptOrthography.normalize(segment.text, vocabulary: recognitionVocabulary)
                return revised
            }
        var deferredSubtitles: [DeferredSubtitleFallback] = []
        let deferredPrimaryIDs = Set(deferredPrimaryRevisions.map(\.segmentID))
        localized = try await verifySubtitleCredits(localized, files: preparedFiles, model: model,
            russian: russian, vocabulary: recognitionVocabulary, performance: performance, diagnostics: collectDiagnostics,
            skipping: deferredPrimaryIDs, deferredFallbacks: &deferredSubtitles)
        await reportUpdate(progressScale.interpolate(finRange, unit: 0.33), finRange.upperBound, L("Завершаю проверку"), true)
        // Shared context can decode one physical word twice, or damage both
        // pieces of a cut word. Cached acoustic anchors gate any extra replay;
        // differing forms additionally require an unprompted full Qwen decode.
        if let russian {
            for pair in RecognitionBoundaryRepair.adjacentPairs(localized) {
                let left = localized[pair.left], right = localized[pair.right]
                guard let a = firstPass.recoveredAudio[left.id], let b = firstPass.recoveredAudio[right.id], a.gap == b.gap,
                      abs(a.evidence.upperBound - b.evidence.lowerBound) < 1.0 / 16000,
                      left.audioFile == right.audioFile, let fileName = left.audioFile,
                      let url = preparedFiles.first(where: { $0.0.lastPathComponent == fileName })?.0,
                      let leftBounds = firstPass.bounds[left.id], let rightBounds = firstPass.bounds[right.id],
                      let leftHypothesis = firstPass.hypotheses[left.id], let rightHypothesis = firstPass.hypotheses[right.id],
                      leftHypothesis.words.count >= 2, rightHypothesis.words.count >= 2 else { continue }
                let lower = max(leftBounds.lowerBound, rightBounds.lowerBound)
                let upper = min(leftBounds.upperBound, rightBounds.upperBound)
                guard upper > lower else { continue }
                func shifted(_ words: [RecognitionTimedWord], by offset: Double) -> [RecognitionTimedWord] {
                    words.map { RecognitionTimedWord(text: $0.text, start: $0.start + offset, end: $0.end + offset) }
                }
                let leftWords = shifted(leftHypothesis.words, by: leftBounds.lowerBound)
                let rightWords = shifted(rightHypothesis.words, by: rightBounds.lowerBound)
                let exactDuplicate = RecognitionBoundaryOverlap.candidate(left: left.text, right: right.text) != nil
                let repairProbe = RecognitionBoundaryRepair.probe(left: left.text, right: right.text,
                    leftWords: leftWords, rightWords: rightWords, cut: b.evidence.lowerBound, sharedAudio: lower..<upper)
                guard exactDuplicate || repairProbe != nil else { continue }
                let union = a.gap.upperBound - a.gap.lowerBound <= 30
                    ? a.gap : leftBounds.lowerBound..<rightBounds.upperBound
                guard union.upperBound - union.lowerBound <= 30 else { continue }
                try Task.checkCancellation()
                guard let samples = try? self.contextSamples(url, start: union.lowerBound, end: union.upperBound) else { continue }
                let began = ContinuousClock.now
                let evidence = acousticRecognition(samples, using: russian, session: model, caller: "language-evidence")
                try await pace(performance, after: began)
                try Task.checkCancellation()
                guard let evidence else { continue }
                let words = shifted(evidence.words, by: union.lowerBound)
                if exactDuplicate, let revised = RecognitionBoundaryOverlap.revisedRight(left: left.text, right: right.text,
                    leftWords: leftWords, rightWords: rightWords, unionWords: words, cut: b.evidence.lowerBound,
                    sharedAudio: lower..<upper) {
                    localized[pair.right].text = revised
                    if collectDiagnostics {
                        contextDiagnostics.append(["kind": "shared-boundary-word", "start": String(right.start),
                            "source": right.text, "candidate": revised])
                    }
                    continue
                }
                guard let repairProbe, let proposal = RecognitionBoundaryRepair.proposal(repairProbe, unionWords: words) else { continue }
                try Task.checkCancellation()
                let replayBegan = ContinuousClock.now
                let maxTokens = min(384, max(40, Int(Double(samples.count) / 16000 * 12) + 16))
                guard model.canVerify else { continue }
                let verifier: Qwen3ASRModel
                do { verifier = try await verificationModel(model, russian: russian) }
                catch is ParakeetRecognitionSession.VerifierUnavailable { continue }
                let reread = verify(samples, with: verifier, session: model, acoustic: russian, maxTokens: maxTokens,
                                    context: "", language: "Russian")
                try await pace(performance, after: replayBegan)
                try Task.checkCancellation()
                guard reread.language?.lowercased() == "russian",
                      let revision = RecognitionBoundaryRepair.confirm(proposal, reread: reread.text, normalizeReplacement: { token in
                          TranscriptOrthography.normalize(spokenVocabulary.apply(to: token), vocabulary: recognitionVocabulary)
                      }) else { continue }
                localized[pair.left].text = TranscriptOrthography.normalize(revision.left, vocabulary: recognitionVocabulary)
                localized[pair.right].text = TranscriptOrthography.normalize(revision.right, vocabulary: recognitionVocabulary)
                if collectDiagnostics {
                    contextDiagnostics.append(["kind": "shared-boundary-repair", "start": String(right.start),
                        "sourceLeft": left.text, "source": right.text,
                        "candidateLeft": revision.left, "candidate": revision.right,
                        "independent": evidence.text, "reread": reread.text])
                }
            }
        }
        await reportUpdate(progressScale.interpolate(finRange, unit: 0.55), finRange.upperBound, L("Завершаю проверку"), true)
        let deferredSubtitleIDs = Set(deferredSubtitles.map(\.segmentID))
        let meetingLangResult = try await verifyMeetingLanguageCore(localized, firstPass: firstPass.segments, files: preparedFiles, model: model, russian: russian,
            vocabulary: recognitionVocabulary, performance: performance, diagnostics: collectDiagnostics,
            skipping: deferredSubtitleIDs.union(deferredPrimaryIDs), preceding: live ? recentLanguageSegments : [],
            deferPrimaryBatch: !model.keepPrimaryResident, allowMeetingFallback: !live)
        localized = meetingLangResult.segments
        let deferredLanguageFallbacks = meetingLangResult.deferredFallbacks
        let deferredLanguageMasks = meetingLangResult.maskedParts
        await reportUpdate(progressScale.interpolate(finRange, unit: 0.85), finRange.upperBound, L("Завершаю проверку"), true)
        let hasDeferredPrimaryBatch = !deferredPrimaryRevisions.isEmpty || !deferredSubtitles.isEmpty || !deferredLanguageFallbacks.isEmpty
        if hasDeferredPrimaryBatch {
            if !model.keepPrimaryResident { model.releaseVerifier() }
            if !deferredPrimaryRevisions.isEmpty {
                localized = try await applyDeferredContextualRevisions(
                    deferredPrimaryRevisions,
                    to: localized,
                    originalSegments: sorted,
                    checkpoint: checkpoint,
                    checkpointURL: checkpointURL,
                    model: model,
                    vocabulary: recognitionVocabulary,
                    performance: performance
                )
            }
            if !deferredSubtitles.isEmpty {
                localized = try await applyDeferredSubtitleCredits(deferredSubtitles, to: localized, model: model,
                    vocabulary: recognitionVocabulary, performance: performance, diagnostics: collectDiagnostics)
            }
            if !deferredLanguageFallbacks.isEmpty {
                localized = try await applyDeferredMeetingLanguageFallbacks(
                    deferredLanguageFallbacks,
                    to: localized,
                    firstPass: firstPass.segments,
                    maskedPartsByID: deferredLanguageMasks,
                    preceding: live ? recentLanguageSegments : [],
                    model: model,
                    vocabulary: recognitionVocabulary,
                    performance: performance,
                    diagnostics: collectDiagnostics,
                    allowMeetingFallback: !live
                )
            }
        }
        await reportUpdate(finRange.upperBound, finRange.upperBound, L("Завершаю проверку"), false)
        if !retainProcessedMicrophone, let generated {
            for i in localized.indices where localized[i].audioFile == generated.lastPathComponent {
                localized[i].audioFile = sourceMicrophone?.lastPathComponent
            }
        }
        if live, let end = localized.map(\.end).max() {
            // A context-dependent correction must not establish the language of
            // later windows, and its disproven Latin source is not an anchor.
            let independent = localized.filter(BackchannelLanguage.canRestoreLanguageAnchor)
            recentLanguageSegments = (recentLanguageSegments + independent).filter { $0.end >= end - 60 }
            let sortedByID = Dictionary(sorted.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
            let resolvedByID = Dictionary(languageResolved.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
            let firstPassByID = Dictionary(firstPass.segments.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
            for segment in localized {
                let id = segment.id
                let hasEvidence = firstPass.backchannels[id] != nil
                    || firstPass.lexicalBackchannels[id] != nil
                    || firstPass.uncertainShortLanguage.contains(id)
                let isLatinFiller = segment.text.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) })
                    && BackchannelLanguage.russianSpelling(ofFiller: segment.text) != nil
                guard hasEvidence || isLatinFiller,
                      let sortedText = sortedByID[id],
                      resolvedByID[id] == sortedText,
                      segment.text == TranscriptOrthography.normalize(sortedText, vocabulary: recognitionVocabulary),
                      !hasEvidence || firstPassByID[id] == sortedText else { continue }
                pendingLiveLanguage.segmentsByID[id] = segment
                if let backchannel = firstPass.backchannels[id] { pendingLiveLanguage.backchannels[id] = backchannel }
                if let lexical = firstPass.lexicalBackchannels[id] { pendingLiveLanguage.lexicalBackchannels[id] = lexical }
                if firstPass.uncertainShortLanguage.contains(id) { pendingLiveLanguage.uncertainShortLanguage.insert(id) }
            }
            pendingLiveLanguage.prune(after: end + 2, olderThan: end - 120)
        }
        }
        try Task.checkCancellation()
        if let generated, localized.contains(where: { $0.audioFile == generated.lastPathComponent }) {
            if scratch != nil, let sourceMicrophone {
                let retained = sourceMicrophone.deletingLastPathComponent().appendingPathComponent(generated.lastPathComponent)
                try FileManager.default.moveItem(at: generated, to: retained)
            }
            keepGenerated = true
        }
        let clusteredSegments = (!live && profiles != nil) ? SpeakerClustering.assign(localized, profiles: profiles!) : localized
        let filteredSegments = RecognitionOverlapFilter.filter(clusteredSegments, preceding: live ? preceding : [])
        let finalSegments = useRussianPipeline
            ? TranscriptOrthography.unifyAlphanumericCodes(
                in: filteredSegments,
                preceding: live ? preceding : [],
                vocabulary: recognitionVocabulary
            )
            : filteredSegments
        await reportUpdate(1, 1, L("Расшифровка готова"), false)
        return WindowPass(segments: finalSegments)
    }

    private func prepareVocabulary(_ vocabulary: String, learnedHints: [String: [String]] = [:]) {
        guard vocabularySource != vocabulary || learnedHintsSource != learnedHints else { return }
        spokenVocabulary = SpokenVocabulary(vocabulary, learnedHints: learnedHints)
        vocabularySource = vocabulary
        learnedHintsSource = learnedHints
    }

    /// Replay selected turns against a frozen meeting transcript and existing
    /// audio. Caller can supply the exact padded file-local decode intervals.
    func replayRecognitionContext(_ frozen: [TranscriptSegment], files: [(URL, Double)],
        modelDirectory: URL, speakerDirectory: URL, verifierDirectory: URL? = nil, vocabulary: String,
        learnedHints: [String: [String]] = [:], selected: Set<UUID>,
        suppliedBounds: [UUID: Range<Double>], repeatFirstPass: Bool) async throws -> [TranscriptSegment] {
        contextDiagnostics = []
        prepareVocabulary(vocabulary, learnedHints: learnedHints)
        let replayPressureMonitor = MemoryPressureMonitor()
        let previousBatchPressureMonitor = batchMemoryPressureMonitor
        batchMemoryPressureMonitor = replayPressureMonitor
        defer {
            replayPressureMonitor.cancel()
            batchMemoryPressureMonitor = previousBatchPressureMonitor
        }
        let memoryPolicy = defaultMemoryPolicy
        let replayPerformance = TranscriptionPerformance(memoryPolicy: memoryPolicy)
        let priorLimit = Memory.cacheLimit
        Memory.cacheLimit = memoryPolicy.mlxSessionCacheLimitBytes
        defer { trackReaders.removeAll(); Memory.clearCache(); malloc_zone_pressure_relief(nil, 0); Memory.cacheLimit = priorLimit }
        let model = try measureRecognition("parakeetLoad") {
            try ParakeetRecognitionSession(primaryDirectory: modelDirectory,
                verifierDirectory: ParakeetRecognitionPolicy.verifierDirectory(explicit: verifierDirectory, speakerDirectory: speakerDirectory),
                keepPrimaryResident: memoryPolicy.keepPrimaryModelResidentInLive,
                memoryPolicy: memoryPolicy)
        }
        let russian = try measureRecognition("gigaLoad") {
            try RussianSpeechRecognizer(directory: speakerDirectory.deletingLastPathComponent()
                .appendingPathComponent(RussianSpeechRecognizer.directoryName))
        }
        var segments = frozen.sorted { $0.start < $1.start }
        var bounds = suppliedBounds
        let firstPass = BatchTranscriptionCheckpoint.FirstPass()
        var scriptReadings: [UUID: IsolatedScriptReading] = [:]
        for (url, offset) in files {
            let name = url.lastPathComponent
            let track = segments.indices.filter { segments[$0].audioFile == name }
            for (position, index) in track.enumerated() {
                let segment = segments[index]
                let priorEnd = position > 0 ? segments[track[position - 1]].end : segment.start - 0.5
                let nextStart = position + 1 < track.count ? segments[track[position + 1]].start : segment.end + 0.5
                let start = max(0, segment.start - offset - min(0.25, max(0, (segment.start - priorEnd) / 2)))
                let end = max(start, segment.end - offset + min(0.25, max(0, (nextStart - segment.end) / 2)))
                let interval = suppliedBounds[segment.id] ?? start..<end
                bounds[segment.id] = interval
                guard selected.contains(segment.id) else { continue }
                let samples = try self.contextSamples(url, start: interval.lowerBound, end: interval.upperBound)
                if repeatFirstPass,
                   let recognized = try await recognize(samples, speechStart: segment.start - offset - interval.lowerBound,
                                                  expandedSamples: nil, model: model, russian: russian,
                                                  vocabulary: vocabulary, duration: segment.end - segment.start,
                                                  isMic: name.contains("-mic."), performance: replayPerformance,
                                                  diagnostic: (segment.start, name),
                                                  saveScriptReading: { scriptReadings[segment.id] = $0 }) {
                    segments[index].text = recognized.text
                    segments[index].independentRecognitionLanguage = recognized.independentLanguage
                    recognized.recordEvidence(for: segment.id, in: firstPass)
                } else {
                    firstPass.hypotheses[segment.id] = acousticRecognition(samples, using: russian, session: model, caller: "first-pass-hypothesis")
                }
            }
        }
        firstPass.segments = segments
        let revised = try await contextualRevision(segments, preceding: [], files: files, bounds: bounds,
            hypotheses: firstPass.hypotheses, model: model, russian: russian, vocabulary: vocabulary,
            scriptReadings: scriptReadings, performance: replayPerformance, collectDiagnostics: true, selected: selected,
            progressScale: BatchProgressScale(hasEchoCancellation: false, contextualVerification: true)) { _, _, _ in }
        let languageResolved = BackchannelLanguage.resolve(revised, evidence: firstPass, preceding: [],
            vocabulary: vocabulary, allowMeetingFallback: true)
        let resolved = zip(revised, languageResolved).map { original, segment in
            guard selected.contains(segment.id) else { return original }
            var turn = segment
            turn.text = TranscriptOrthography.normalize(segment.text, vocabulary: vocabulary)
            return turn
        }
        var ignoredSubtitles: [DeferredSubtitleFallback] = []
        let credited = try await verifySubtitleCredits(resolved, files: files, model: model, russian: russian, vocabulary: vocabulary,
            performance: replayPerformance, diagnostics: true, selected: selected, deferredFallbacks: &ignoredSubtitles)
        let languageVerified = try await verifyMeetingLanguage(credited, firstPass: firstPass.segments, files: files, model: model, russian: russian, vocabulary: vocabulary,
            performance: replayPerformance, diagnostics: true, selected: selected, allowMeetingFallback: true)
        return TranscriptOrthography.unifyAlphanumericCodes(in: languageVerified, vocabulary: vocabulary)
    }

    private func meetingLanguageNeighbors(_ segments: [TranscriptSegment]) -> [UUID: (Double?, Double?)] {
        let tracks = Dictionary(grouping: segments, by: \.audioFile)
        var neighbors: [UUID: (Double?, Double?)] = [:]
        for track in tracks.values {
            let turns = track.sorted { $0.start < $1.start }
            for index in turns.indices {
                neighbors[turns[index].id] = (
                    index > 0 ? turns[index - 1].end : nil,
                    index + 1 < turns.count ? turns[index + 1].start : nil)
            }
        }
        return neighbors
    }

    private func paddedMeetingLanguageClip(_ segment: TranscriptSegment, source: String, url: URL, offset: Double,
                                          neighbors: (Double?, Double?)) -> [Float]? {
        guard source.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) else { return nil }
        let (priorEnd, nextStart) = neighbors
        guard let bounds = SegmentAudioRange.paddedTurnBounds(start: segment.start, end: segment.end,
                  offset: offset, previousTurnEnd: priorEnd, nextTurnStart: nextStart),
              abs(bounds.start - max(0, segment.start - offset)) >= 0.001
                || abs(bounds.end - (segment.end - offset)) >= 0.001,
              let samples = try? contextSamples(url, start: bounds.start, end: bounds.end),
              !samples.isEmpty, abs(Double(samples.count) / 16_000 - bounds.duration) <= 0.03 else { return nil }
        return samples
    }

    private struct DeferredMeetingLanguageFallback {
        let segmentID: UUID
        let start: Double
        let source: String
        let clip: [Float]
        let acoustic: String?
        let reread: String?
    }

    private struct DeferredContextualPrimaryRevision {
        let segmentID: UUID
        let originalIndex: Int
        let start: Double
        let apply: () -> (text: String, independentLanguage: Bool?)?
    }

    /// Check the final reading, after contextual edits, while the exact audio track is still available.
    /// The first turn in a live window gets the same language policy as a turn in a completed meeting.
    private func verifyMeetingLanguage(_ segments: [TranscriptSegment], firstPass: [TranscriptSegment], files: [(URL, Double)], model: ParakeetRecognitionSession,
        russian: RussianSpeechRecognizer?, vocabulary: String, performance: TranscriptionPerformance,
        diagnostics: Bool, selected: Set<UUID>? = nil, skipping: Set<UUID> = [], preceding: [TranscriptSegment] = [],
        allowMeetingFallback: Bool = false) async throws -> [TranscriptSegment] {
        try await verifyMeetingLanguageCore(segments, firstPass: firstPass, files: files, model: model,
            russian: russian, vocabulary: vocabulary, performance: performance, diagnostics: diagnostics,
            selected: selected, skipping: skipping, preceding: preceding, deferPrimaryBatch: false,
            allowMeetingFallback: allowMeetingFallback).segments
    }

    private func verifyMeetingLanguageCore(_ segments: [TranscriptSegment], firstPass: [TranscriptSegment], files: [(URL, Double)], model: ParakeetRecognitionSession,
        russian: RussianSpeechRecognizer?, vocabulary: String, performance: TranscriptionPerformance,
        diagnostics: Bool, selected: Set<UUID>? = nil, skipping: Set<UUID> = [], preceding: [TranscriptSegment] = [],
        deferPrimaryBatch: Bool = false, allowMeetingFallback: Bool = false) async throws
        -> (segments: [TranscriptSegment], deferredFallbacks: [DeferredMeetingLanguageFallback], maskedParts: [UUID: [String]]) {
        var verified = segments
        var maskedParts: [Int: [String]] = [:]
        var maskedByID: [UUID: [String]] = [:]
        lazy var originals = Dictionary(firstPass.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        var primaryFallbacks: [DeferredMeetingLanguageFallback] = []
        let neighbors = meetingLanguageNeighbors(segments)
        for (index, segment) in segments.enumerated() {
            guard selected?.contains(segment.id) != false, !skipping.contains(segment.id) else { continue }
            // An earlier context check may have marked a foreign reading unclear.
            // Keep its own audio eligible for the same isolated recovery.
            let source = segment.text == "Неразборчиво" ? originals[segment.id] ?? segment.text : segment.text
            guard let parts = MeetingRecognitionLanguage.unmaskedParts(of: source, vocabulary: vocabulary) else { continue }
            try Task.checkCancellation()
            maskedParts[index] = parts
            maskedByID[segment.id] = parts
            verified[index].text = segment.text == "Неразборчиво" ? segment.text : parts.joined(separator: "…")
            verified[index].independentRecognitionLanguage = false
            let duration = segment.end - segment.start
            guard model.canVerify || russian != nil, duration > 0, duration <= 32,
                  let (url, offset) = files.first(where: { $0.0.lastPathComponent == segment.audioFile }),
                  offset.isFinite else { continue }

            let exactStart = max(0, segment.start - offset)
            let exactEnd = segment.end - offset
            guard exactEnd > exactStart,
                  let exactClip = try? self.contextSamples(url, start: exactStart, end: exactEnd),
                  !exactClip.isEmpty, abs(Double(exactClip.count) / 16_000 - duration) <= 0.03 else { continue }
            let clip = paddedMeetingLanguageClip(segment, source: source, url: url, offset: offset,
                neighbors: neighbors[segment.id] ?? (nil, nil)) ?? exactClip

            let began = ContinuousClock.now
            let cachedPrimary = precomputedPrimary[AudioFingerprint(clip)] ?? precomputedPrimary[AudioFingerprint(exactClip)]
            let acoustic = acousticRecognition(clip, using: russian, session: model, caller: "meeting-language")?.text
            func confirmed(_ candidate: String, by other: String?) -> String? {
                MeetingRecognitionLanguage.confirmedText(candidate, corroboration: other, original: source, vocabulary: vocabulary)
            }
            var primary: String? = cachedPrimary
            if primary == nil && model.keepPrimaryResident {
                primary = primaryGenerate(clip, model: model, caller: "meeting-language")
            }
            var candidate = primary.flatMap { confirmed($0, by: acoustic) }
            var reread: String?
            if candidate == nil, model.canVerify {
                do {
                    let verifier = try await verificationModel(model, russian: russian)
                    let reading = verify(clip, with: verifier, session: model, acoustic: russian,
                        maxTokens: min(384, max(40, Int(duration * 12) + 16)),
                        context: "", language: "Russian").text
                    reread = reading
                    candidate = confirmed(reading, by: acoustic) ?? primary.flatMap { confirmed(reading, by: $0) }
                } catch is ParakeetRecognitionSession.VerifierUnavailable { }
            }
            if candidate == nil, let reread, let primary {
                candidate = MeetingRecognitionLanguage.confirmedEnding(reread, primary: primary, acoustic: acoustic,
                    original: source, vocabulary: vocabulary)
            }
            // In batch mode when Qwen is usable, finish all Qwen reads first rather than
            // unloading Qwen mid-loop for a cache-missed Parakeet decode, then batch any
            // rare Parakeet fallbacks once after releasing Qwen.
            let deferPrimary = !model.keepPrimaryResident && primary == nil && model.isVerifierLoaded
            if candidate == nil, primary == nil, !deferPrimary {
                let fallbackPrimary = primaryGenerate(clip, model: model, caller: "meeting-language")
                primary = fallbackPrimary
                candidate = confirmed(fallbackPrimary, by: acoustic)
                if candidate == nil, let reread {
                    candidate = confirmed(reread, by: fallbackPrimary)
                        ?? MeetingRecognitionLanguage.confirmedEnding(reread, primary: fallbackPrimary, acoustic: acoustic,
                            original: source, vocabulary: vocabulary)
                }
            }
            if candidate == nil, deferPrimary {
                primaryFallbacks.append(DeferredMeetingLanguageFallback(segmentID: segment.id, start: segment.start,
                    source: source, clip: clip, acoustic: acoustic, reread: reread))
                try await pace(performance, after: began)
                try Task.checkCancellation()
                continue
            }
            if let candidate {
                verified[index].text = TranscriptOrthography.normalize(spokenVocabulary.apply(to: candidate), vocabulary: vocabulary)
            }
            if diagnostics {
                contextDiagnostics.append(["kind": "meeting-language", "start": String(segment.start), "source": source,
                    "primary": primary ?? "", "independent": acoustic ?? "", "reread": reread ?? "", "candidate": verified[index].text])
            }
            try await pace(performance, after: began)
            try Task.checkCancellation()
        }
        if !primaryFallbacks.isEmpty {
            if deferPrimaryBatch {
                return (verified, primaryFallbacks, maskedByID)
            }
            model.releaseVerifier()
            for item in primaryFallbacks {
                guard let index = verified.firstIndex(where: { $0.id == item.segmentID }) else { continue }
                try Task.checkCancellation()
                let began = ContinuousClock.now
                let primary = primaryGenerate(item.clip, model: model, caller: "meeting-language-deferred")
                func confirmed(_ candidate: String, by other: String?) -> String? {
                    MeetingRecognitionLanguage.confirmedText(candidate, corroboration: other, original: item.source, vocabulary: vocabulary)
                }
                var candidate = confirmed(primary, by: item.acoustic)
                if candidate == nil, let reread = item.reread {
                    candidate = confirmed(reread, by: primary)
                        ?? MeetingRecognitionLanguage.confirmedEnding(reread, primary: primary, acoustic: item.acoustic,
                            original: item.source, vocabulary: vocabulary)
                }
                if let candidate {
                    verified[index].text = TranscriptOrthography.normalize(spokenVocabulary.apply(to: candidate), vocabulary: vocabulary)
                }
                if diagnostics {
                    contextDiagnostics.append(["kind": "meeting-language", "start": String(item.start), "source": item.source,
                        "primary": primary, "independent": item.acoustic ?? "", "reread": item.reread ?? "", "candidate": verified[index].text])
                }
                try await pace(performance, after: began)
            }
        }
        guard !maskedParts.isEmpty else { return (verified, [], maskedByID) }
        let resolved = MeetingRecognitionLanguage.resolveRevisedFillers(verified, maskedParts: maskedParts,
            originals: originals, preceding: preceding, vocabulary: vocabulary,
            allowMeetingFallback: allowMeetingFallback)
        return (resolved, [], maskedByID)
    }

    private func applyDeferredMeetingLanguageFallbacks(
        _ fallbacks: [DeferredMeetingLanguageFallback],
        to segments: [TranscriptSegment],
        firstPass: [TranscriptSegment],
        maskedPartsByID: [UUID: [String]],
        preceding: [TranscriptSegment],
        model: ParakeetRecognitionSession,
        vocabulary: String,
        performance: TranscriptionPerformance,
        diagnostics: Bool,
        allowMeetingFallback: Bool = false
    ) async throws -> [TranscriptSegment] {
        guard !fallbacks.isEmpty else { return segments }
        var verified = segments
        lazy var originals = Dictionary(firstPass.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        for item in fallbacks {
            guard let index = verified.firstIndex(where: { $0.id == item.segmentID }) else { continue }
            try Task.checkCancellation()
            let began = ContinuousClock.now
            let primary = primaryGenerate(item.clip, model: model, caller: "meeting-language-deferred")
            func confirmed(_ candidate: String, by other: String?) -> String? {
                MeetingRecognitionLanguage.confirmedText(candidate, corroboration: other, original: item.source, vocabulary: vocabulary)
            }
            var candidate = confirmed(primary, by: item.acoustic)
            if candidate == nil, let reread = item.reread {
                candidate = confirmed(reread, by: primary)
                    ?? MeetingRecognitionLanguage.confirmedEnding(reread, primary: primary, acoustic: item.acoustic,
                        original: item.source, vocabulary: vocabulary)
            }
            if let candidate {
                verified[index].text = TranscriptOrthography.normalize(spokenVocabulary.apply(to: candidate), vocabulary: vocabulary)
            }
            if diagnostics {
                contextDiagnostics.append(["kind": "meeting-language", "start": String(item.start), "source": item.source,
                    "primary": primary, "independent": item.acoustic ?? "", "reread": item.reread ?? "", "candidate": verified[index].text])
            }
            try await pace(performance, after: began)
        }
        var maskedByIndex: [Int: [String]] = [:]
        for (index, segment) in verified.enumerated() {
            if let parts = maskedPartsByID[segment.id] {
                maskedByIndex[index] = parts
            }
        }
        guard !maskedByIndex.isEmpty else { return verified }
        return MeetingRecognitionLanguage.resolveRevisedFillers(verified, maskedParts: maskedByIndex,
            originals: originals, preceding: preceding, vocabulary: vocabulary,
            allowMeetingFallback: allowMeetingFallback)
    }

    private func applyDeferredContextualRevisions(
        _ revisions: [DeferredContextualPrimaryRevision],
        to segments: [TranscriptSegment],
        originalSegments: [TranscriptSegment],
        checkpoint: BatchTranscriptionCheckpoint?,
        checkpointURL: URL?,
        model: ParakeetRecognitionSession,
        vocabulary: String,
        performance: TranscriptionPerformance
    ) async throws -> [TranscriptSegment] {
        guard !revisions.isEmpty else { return segments }
        var revised = segments
        var appliedIDs: Set<UUID> = []
        for pending in revisions {
            try Task.checkCancellation()
            guard !appliedIDs.contains(pending.segmentID),
                  let index = revised.firstIndex(where: { $0.id == pending.segmentID }) else { continue }
            let clipStarted = ContinuousClock.now
            if let update = pending.apply() {
                appliedIDs.insert(pending.segmentID)
                revised[index].text = TranscriptOrthography.normalize(update.text, vocabulary: vocabulary)
                if let independent = update.independentLanguage {
                    revised[index].independentRecognitionLanguage = independent
                }
            }
            if let checkpoint, pending.originalIndex < originalSegments.count {
                checkpoint.recordRevisionUpdate(segment: originalSegments[pending.originalIndex], text: revised[index].text)
            }
            if model.memoryPolicy.isConstrained {
                drainMemoryPressureCacheFlush()
                try await paceClip(performance, after: clipStarted)
            }
        }
        if let checkpoint, let checkpointURL {
            try await ProtectedFileRead.waitForAccess(read: {
                try checkpoint.save(to: checkpointURL, force: true)
            }, onDenied: {})
        }
        return revised
    }

    private struct DeferredSubtitleFallback {
        let segmentID: UUID
        let start: Double
        let source: String
        let clip: [Float]
        let expandedClip: [Float]?
        let acoustic: String?
        let reread: STTOutput?
    }

    /// A credit can come from the primary decoder or a later revision. Verify
    /// the final wording on the actual turn without either prompt or neighbors.
    private func verifySubtitleCredits(_ segments: [TranscriptSegment], files: [(URL, Double)], model: ParakeetRecognitionSession,
        russian: RussianSpeechRecognizer?, vocabulary: String, performance: TranscriptionPerformance,
        diagnostics: Bool, selected: Set<UUID>? = nil, skipping: Set<UUID> = [],
        deferredFallbacks: inout [DeferredSubtitleFallback]) async throws -> [TranscriptSegment] {
        guard model.canVerify || russian != nil else { return segments }
        var verified = segments
        for index in segments.indices.reversed() {
            let segment = segments[index]
            let duration = segment.end - segment.start
            guard selected?.contains(segment.id) != false, !skipping.contains(segment.id),
                  RecognitionSubtitleCredit.needsVerification(segment.text),
                  duration > 0, duration <= 30,
                  let (url, offset) = files.first(where: { $0.0.lastPathComponent == segment.audioFile }),
                  let clip = try? self.contextSamples(url, start: segment.start - offset, end: segment.end - offset),
                  !clip.isEmpty, abs(Double(clip.count) / 16_000 - duration) <= 0.03 else { continue }
            try Task.checkCancellation()
            let began = ContinuousClock.now
            let acoustic = acousticRecognition(clip, using: russian, session: model, caller: "subtitle-credit")
            var reread: STTOutput?
            if model.canVerify {
                do {
                    let verifier = try await verificationModel(model, russian: russian)
                    reread = verify(clip, with: verifier, session: model, acoustic: russian, maxTokens: min(384, max(64, Int(duration * 16))),
                                    context: "", language: nil)
                } catch is ParakeetRecognitionSession.VerifierUnavailable { }
            }
            try Task.checkCancellation()
            let padding = min(3.5, (30 - duration) / 2)
            let wideClip: [Float]? = padding > 0
                ? (try? self.contextSamples(url, start: segment.start - offset - padding, end: segment.end - offset + padding))
                    .flatMap { $0.count > clip.count + 1_600 ? $0 : nil }
                : nil
            let cached = cachedPrimary(clip)
            let deferPrimary = !model.keepPrimaryResident && model.isVerifierLoaded
                && (cached == nil || (wideClip != nil && cachedPrimary(wideClip!) == nil))
            if deferPrimary {
                deferredFallbacks.append(DeferredSubtitleFallback(
                    segmentID: segment.id, start: segment.start, source: segment.text,
                    clip: clip, expandedClip: wideClip, acoustic: acoustic?.text, reread: reread
                ))
                try await pace(performance, after: began)
                continue
            }
            let primary = cached ?? primaryGenerate(clip, model: model, caller: "subtitle-credit")
            var expandedPrimary: String?
            let decision = RecognitionSubtitleCredit.decision(for: segment.text, primary: primary, verifier: reread?.text,
                language: reread?.language, acoustic: acoustic?.text) {
                    guard let wideClip else { return nil }
                    expandedPrimary = self.primaryGenerate(wideClip, model: model, caller: "subtitle-credit-wide")
                    return expandedPrimary
                }
            try await pace(performance, after: began)
            try Task.checkCancellation()
            if diagnostics {
                contextDiagnostics.append(["kind": "subtitle-credit", "start": String(segment.start), "source": segment.text,
                    "primary": primary, "independent": acoustic?.text ?? "", "reread": reread?.text ?? "",
                    "expandedPrimary": expandedPrimary ?? "", "decision": String(describing: decision)])
            }
            switch decision {
            case .keep: break
            case .silence: verified.remove(at: index)
            case .unclear:
                verified[index].text = "Неразборчиво"
                verified[index].independentRecognitionLanguage = false
            case .speech(let heard):
                verified[index].text = TranscriptOrthography.normalize(spokenVocabulary.apply(to: heard), vocabulary: vocabulary)
                verified[index].independentRecognitionLanguage = true
            }
        }
        return verified
    }

    private func applyDeferredSubtitleCredits(_ fallbacks: [DeferredSubtitleFallback], to segments: [TranscriptSegment],
        model: ParakeetRecognitionSession, vocabulary: String, performance: TranscriptionPerformance,
        diagnostics: Bool) async throws -> [TranscriptSegment] {
        guard !fallbacks.isEmpty else { return segments }
        if !model.keepPrimaryResident { model.releaseVerifier() }
        var verified = segments
        for item in fallbacks {
            try Task.checkCancellation()
            guard let index = verified.firstIndex(where: { $0.id == item.segmentID }) else { continue }
            let began = ContinuousClock.now
            let primary = primaryGenerate(item.clip, model: model, caller: "subtitle-credit-deferred")
            var expandedPrimary: String?
            let decision = RecognitionSubtitleCredit.decision(for: item.source, primary: primary, verifier: item.reread?.text,
                language: item.reread?.language, acoustic: item.acoustic) {
                    guard let wide = item.expandedClip else { return nil }
                    expandedPrimary = self.primaryGenerate(wide, model: model, caller: "subtitle-credit-wide-deferred")
                    return expandedPrimary
                }
            try await pace(performance, after: began)
            if diagnostics {
                contextDiagnostics.append(["kind": "subtitle-credit", "start": String(item.start), "source": item.source,
                    "primary": primary, "independent": item.acoustic ?? "", "reread": item.reread?.text ?? "",
                    "expandedPrimary": expandedPrimary ?? "", "decision": String(describing: decision)])
            }
            switch decision {
            case .keep: break
            case .silence: verified.remove(at: index)
            case .unclear:
                verified[index].text = "Неразборчиво"
                verified[index].independentRecognitionLanguage = false
            case .speech(let heard):
                verified[index].text = TranscriptOrthography.normalize(spokenVocabulary.apply(to: heard), vocabulary: vocabulary)
                verified[index].independentRecognitionLanguage = true
            }
        }
        return verified
    }

    private struct RecognizedSpeech {
        var text: String
        var russianBackchannel: String?
        var russianLexical: String?
        var uncertainLanguage = false
        var independentLanguage: Bool?
        var acoustic: RecognitionAcousticResult?

        func recordEvidence(for id: UUID, in firstPass: BatchTranscriptionCheckpoint.FirstPass) {
            firstPass.backchannels[id] = russianBackchannel
            firstPass.lexicalBackchannels[id] = russianLexical
            if uncertainLanguage { firstPass.uncertainShortLanguage.insert(id) }
            firstPass.hypotheses[id] = acoustic
        }
    }

    private func contextualRevision(_ segments: [TranscriptSegment], preceding: [TranscriptSegment],
        files: [(URL, Double)], bounds: [UUID: Range<Double>], hypotheses: [UUID: RecognitionAcousticResult], model: ParakeetRecognitionSession,
        russian: RussianSpeechRecognizer?, vocabulary: String, scriptReadings: [UUID: IsolatedScriptReading],
        verifiedPromptTerms: [UUID: Set<String>] = [:],
        performance: TranscriptionPerformance, collectDiagnostics: Bool,
        selected: Set<UUID>? = nil, checkpoint: BatchTranscriptionCheckpoint? = nil, checkpointURL: URL? = nil,
        progressScale: BatchProgressScale,
        progress: @escaping @Sendable (Double, Double?, String) async -> Void) async throws -> [TranscriptSegment] {
        try await contextualRevisionCore(segments, preceding: preceding, files: files, bounds: bounds,
            hypotheses: hypotheses, model: model, russian: russian, vocabulary: vocabulary,
            scriptReadings: scriptReadings, verifiedPromptTerms: verifiedPromptTerms,
            performance: performance, collectDiagnostics: collectDiagnostics, selected: selected,
            checkpoint: checkpoint, checkpointURL: checkpointURL, progressScale: progressScale,
            deferFinalPrimaryBatch: false, progress: progress).segments
    }

    /// Use a frozen, chronological first pass from both tracks. A proposed
    /// correction never becomes evidence for a later correction in this pass.
    private func contextualRevisionCore(_ segments: [TranscriptSegment], preceding: [TranscriptSegment],
        files: [(URL, Double)], bounds: [UUID: Range<Double>], hypotheses: [UUID: RecognitionAcousticResult], model: ParakeetRecognitionSession,
        russian: RussianSpeechRecognizer?, vocabulary: String, scriptReadings: [UUID: IsolatedScriptReading],
        verifiedPromptTerms: [UUID: Set<String>] = [:],
        performance: TranscriptionPerformance, collectDiagnostics: Bool,
        selected: Set<UUID>? = nil, checkpoint: BatchTranscriptionCheckpoint? = nil, checkpointURL: URL? = nil,
        progressScale: BatchProgressScale,
        deferFinalPrimaryBatch: Bool = false,
        progress: @escaping @Sendable (Double, Double?, String) async -> Void) async throws
        -> (segments: [TranscriptSegment], deferredPrimary: [DeferredContextualPrimaryRevision]) {
        let contextTiming = beginPerformanceInterval()
        defer { endPerformanceInterval(contextTiming, kind: "contextTotal") }
        let contextRange = progressScale.contextualRange
        let mainContextEnd = progressScale.interpolate(contextRange, unit: 0.92)
        let mainContextRange = contextRange.lowerBound...mainContextEnd
        let deferredContextRange = mainContextEnd...contextRange.upperBound
        func recordFirstPass(_ segment: TranscriptSegment) {
            var event = ["kind": "first-pass", "id": segment.id.uuidString,
                         "start": String(segment.start), "end": String(segment.end),
                         "track": segment.audioFile ?? "", "speaker": segment.speaker, "source": segment.text,
                         "independent": hypotheses[segment.id]?.text ?? ""]
            if let range = bounds[segment.id] {
                event["fileLocalStart"] = String(range.lowerBound)
                event["fileLocalEnd"] = String(range.upperBound)
            }
            if let independent = segment.independentRecognitionLanguage {
                event["independentRecognitionLanguage"] = independent ? "true" : "false"
            }
            if let mixed = segment.speakerEvidenceIsMixed {
                event["speakerEvidenceIsMixed"] = mixed ? "true" : "false"
            }
            contextDiagnostics.append(event)
        }
        guard let russian, model.canVerify else {
            try Task.checkCancellation()
            if collectDiagnostics {
                for segment in segments { recordFirstPass(segment) }
            }
            await progress(contextRange.upperBound, contextRange.upperBound, L("Уточняю по контексту"))
            return (segments, [])
        }
        let baseVocabulary = vocabulary
        let snapshot = RecognitionContext(
            segments: segments,
            preceding: preceding,
            independentBySegmentID: hypotheses.mapValues(\.text)
        )
        var revised = segments
        var deferredPrimaryRevisions: [(index: Int, apply: () -> (text: String, independentLanguage: Bool?)?)] = []
        do {
        let start = min(max(0, checkpoint?.revisionCount ?? 0), segments.count)
        for index in 0..<start {
            if let text = checkpoint?.revisions[revised[index].id] { revised[index].text = text }
        }
        func segmentFraction(_ index: Int) -> Double {
            progressScale.interpolate(mainContextRange, unit: Double(index) / Double(max(1, segments.count)))
        }
        func saveRevision(through index: Int, force: Bool) async throws {
            guard let checkpoint, let checkpointURL else { return }
            let fraction = progressScale.interpolate(contextRange, unit: Double(index + 1) / Double(max(1, segments.count)))
            checkpoint.recordRevision(index: index, segment: segments[index], text: revised[index].text, progress: fraction)
            try await ProtectedFileRead.waitForAccess(read: {
                try checkpoint.save(to: checkpointURL, force: force)
            }, onDenied: {})
        }
        var lastReportedIndex = start - 1
        var lastWorkAtIndex: Int?
        for (index, segment) in segments.enumerated().dropFirst(start) {
            // Reaching the next iteration also commits utterances that needed no edits,
            // but hold checkpoint progress before the earliest unresolved deferred revision.
            if index > start && deferredPrimaryRevisions.isEmpty {
                try await saveRevision(through: index - 1, force: false)
            }
            try Task.checkCancellation()
            if lastWorkAtIndex != nil || index == start || index - lastReportedIndex >= 4 || index == segments.count - 1 {
                lastWorkAtIndex = nil
                lastReportedIndex = index
                let f = segmentFraction(index)
                let nextF = segmentFraction(index + 1)
                await progress(f, progressScale.ceiling(from: f, stepEnd: nextF, stageRange: mainContextRange),
                               Lfmt("Уточняю по контексту · %@", timecode(segment.start)))
            }
            func loadContextVerifier() async throws -> Qwen3ASRModel {
                lastWorkAtIndex = index
                let f = segmentFraction(index)
                let nextF = segmentFraction(index + 1)
                if !model.isVerifierLoaded {
                    await progress(f, progressScale.ceiling(from: f, stepEnd: f + 0.02, stageRange: mainContextRange),
                                   L("Загружаю модель проверки"))
                } else if lastReportedIndex != index {
                    lastReportedIndex = index
                    await progress(f, progressScale.ceiling(from: f, stepEnd: nextF, stageRange: mainContextRange),
                                   Lfmt("Уточняю по контексту · %@", timecode(segment.start)))
                }
                return try await verificationModel(model, russian: russian)
            }
            if let selected, !selected.contains(segment.id) { continue }
            if collectDiagnostics { recordFirstPass(segment) }
            guard let name = segment.audioFile, let (url, offset) = files.first(where: { $0.0.lastPathComponent == name }),
                  let audioRange = bounds[segment.id] else { continue }
            let duration = segment.end - segment.start
            guard duration <= 30 else { continue }
            if let reply = snapshot.timedReply(for: segment, vocabulary: baseVocabulary) {
                let start = segment.start - offset, end = segment.end - offset, lower = max(0, start - 3.5)
                if let core = try? self.contextSamples(url, start: start, end: end),
                   let isolated = acousticRecognition(core, using: russian, session: model, caller: "timed-reply-core"), reply.canUseIsolated(isolated.text),
                   let wide = try? self.contextSamples(url, start: lower, end: end + 3.5),
                   let acoustic = acousticRecognition(wide, using: russian, session: model, caller: "timed-reply-wide"),
                   let word = reply.candidate(acoustic: acoustic, interval: (start - lower)..<(end - lower), isolated: isolated.text) {
                    let began = ContinuousClock.now
                    let check: STTOutput
                    do {
                        let verifier = try await loadContextVerifier()
                        check = verify(wide, with: verifier, session: model, acoustic: russian, maxTokens: 128, context: "", language: nil)
                    }
                    if !model.keepPrimaryResident && model.isVerifierLoaded && self.cachedPrimary(wide) == nil {
                        deferredPrimaryRevisions.append((index: index, apply: {
                            let accepted = reply.confirmedText(word, verifier: check.text, language: check.language) {
                                self.primaryGenerate(wide, model: model, caller: "timed-reply")
                            }
                            if collectDiagnostics {
                                self.contextDiagnostics.append(["kind": "timed-reply", "start": String(segment.start),
                                    "source": segment.text, "core": isolated.text, "independent": acoustic.text,
                                    "reread": check.text, "language": check.language ?? "", "candidate": accepted ?? ""])
                            }
                            return accepted.map { ($0, nil) }
                        }))
                        try await pace(performance, after: began)
                    } else {
                        let accepted = reply.confirmedText(word, verifier: check.text, language: check.language) {
                            self.primaryGenerate(wide, model: model, caller: "timed-reply")
                        }
                        if collectDiagnostics {
                            contextDiagnostics.append(["kind": "timed-reply", "start": String(segment.start),
                                "source": segment.text, "core": isolated.text, "independent": acoustic.text,
                                "reread": check.text, "language": check.language ?? "", "candidate": accepted ?? ""])
                        }
                        try await pace(performance, after: began)
                        try Task.checkCancellation()
                        if let accepted { revised[index].text = accepted; continue }
                    }
                }
            }
            if !name.contains("-mic."), segment.speakerEvidenceIsMixed != true,
               BackchannelLanguage.shouldVerifyTimedClause(segment.text, duration: duration,
                   vocabulary: baseVocabulary, independentLanguage: segment.independentRecognitionLanguage),
               (segments + preceding).contains(where: {
                   $0.id != segment.id
                       && ($0.audioFile == name
                           || ($0.audioFile?.contains("-remote.") == true && name.contains("-remote.")))
                       && $0.independentRecognitionLanguage != false
                       && max($0.start - segment.end, segment.start - $0.end) <= 15
                       && BackchannelLanguage.isRussianContext($0.text)
               }), !segments.contains(where: {
                   $0.id != segment.id && $0.audioFile == name && $0.start < segment.end && segment.start < $0.end
               }) {
                let start = segment.start - offset, end = segment.end - offset, lower = max(0, start - 3.5)
                if let core = try? self.contextSamples(url, start: start, end: end),
                   let isolated = acousticRecognition(core, using: russian, session: model, caller: "timed-clause-core"), !isolated.words.isEmpty,
                   let wide = try? self.contextSamples(url, start: lower, end: end + 3.5),
                   let evidence = acousticRecognition(wide, using: russian, session: model, caller: "timed-clause-wide"),
                   let phrase = BackchannelLanguage.timedClause(source: segment.text, isolated: isolated,
                       wide: evidence, interval: (start - lower)..<(end - lower)) {
                    let began = ContinuousClock.now
                    let verifier = try await loadContextVerifier()
                    let checked = verify(wide, with: verifier, session: model, acoustic: russian, maxTokens: 128, context: "", language: nil)
                    let phraseConfirmed = checked.language?.lowercased() == "russian" && phrase.confirmed(in: checked.text)
                    let accentedWord = RussianRecognition.words(segment.text).count == 1
                    let needsCorePrimary = segment.independentRecognitionLanguage == true || accentedWord
                    let missInBatch = phraseConfirmed && !model.keepPrimaryResident && model.isVerifierLoaded
                        && (self.cachedPrimary(wide) == nil || (needsCorePrimary && self.cachedPrimary(core) == nil))
                    if missInBatch {
                        let preExact: STTOutput?
                        if accentedWord && segment.independentRecognitionLanguage != true {
                            if model.memoryPolicy.isConstrained {
                                try await paceClip(performance, after: began)
                            }
                            preExact = verify(core, with: verifier, session: model, acoustic: russian, maxTokens: 96, context: "", language: nil)
                        } else {
                            preExact = nil
                        }
                        deferredPrimaryRevisions.append((index: index, apply: {
                            let widePrimary = self.primaryGenerate(wide, model: model, caller: "timed-clause-wide")
                            var corePrimary = ""
                            var accepted = false
                            if phrase.confirmed(in: widePrimary) {
                                if needsCorePrimary {
                                    corePrimary = self.primaryGenerate(core, model: model, caller: "timed-clause-core")
                                    if segment.independentRecognitionLanguage == true {
                                        accepted = BackchannelLanguage.agreedRussianText(isolated.text, corroboration: corePrimary) != nil
                                            || phrase.confirmsRepeatedInstrumental(verifier: checked.text, primary: widePrimary)
                                    } else if !BackchannelLanguage.confirmsLatinSource(original: segment.text, reread: corePrimary),
                                              let exact = preExact {
                                        accepted = !BackchannelLanguage.confirmsLatinSource(original: segment.text, reread: exact.text)
                                    }
                                } else {
                                    accepted = true
                                }
                            }
                            if collectDiagnostics {
                                self.contextDiagnostics.append(["kind": "timed-latin-clause", "start": String(segment.start),
                                    "source": segment.text, "core": isolated.text, "independent": evidence.text,
                                    "reread": checked.text, "widePrimary": widePrimary, "corePrimary": corePrimary,
                                    "candidate": accepted ? phrase.text : ""])
                            }
                            return accepted ? (phrase.text, false) : nil
                        }))
                        try await pace(performance, after: began)
                    } else {
                        var accepted = false
                        let widePrimary = phraseConfirmed ? self.primaryGenerate(wide, model: model, caller: "timed-clause-wide") : ""
                        var corePrimary = ""
                        if phrase.confirmed(in: widePrimary) {
                            // Preserve a previously confirmed source unless the
                            // primary also hears the Russian core or all models
                            // resolve the inflection in its surrounding sentence.
                            if needsCorePrimary {
                                corePrimary = self.primaryGenerate(core, model: model, caller: "timed-clause-core")
                                if segment.independentRecognitionLanguage == true {
                                    accepted = BackchannelLanguage.agreedRussianText(isolated.text, corroboration: corePrimary) != nil
                                        || phrase.confirmsRepeatedInstrumental(verifier: checked.text, primary: widePrimary)
                                } else if !BackchannelLanguage.confirmsLatinSource(original: segment.text, reread: corePrimary) {
                                    if model.memoryPolicy.isConstrained {
                                        try await paceClip(performance, after: began)
                                    }
                                    let verifier = try await loadContextVerifier()
                                    let exact = verify(core, with: verifier, session: model, acoustic: russian, maxTokens: 96, context: "", language: nil)
                                    accepted = !BackchannelLanguage.confirmsLatinSource(original: segment.text, reread: exact.text)
                                }
                            } else {
                                accepted = true
                            }
                        }
                        if collectDiagnostics {
                            contextDiagnostics.append(["kind": "timed-latin-clause", "start": String(segment.start),
                                "source": segment.text, "core": isolated.text, "independent": evidence.text,
                                "reread": checked.text, "widePrimary": widePrimary, "corePrimary": corePrimary,
                                "candidate": accepted ? phrase.text : ""])
                        }
                        try await pace(performance, after: began)
                        try Task.checkCancellation()
                        if accepted {
                            revised[index].text = phrase.text
                            revised[index].independentRecognitionLanguage = false
                            continue
                        }
                    }
                }
            }
            if let clause = snapshot.glossaryClause(for: segment, vocabulary: baseVocabulary) {
                let start = segment.start - offset, end = segment.end - offset, lower = max(0, start - 2)
                if let core = try? self.contextSamples(url, start: start, end: end), !core.isEmpty,
                   let wide = try? self.contextSamples(url, start: lower, end: end + 2), wide.count > core.count,
                   let heard = acousticRecognition(wide, using: russian, session: model, caller: "glossary-clause"), !heard.words.isEmpty {
                    let began = ContinuousClock.now
                    let checked: STTOutput
                    do {
                        let verifier = try await loadContextVerifier()
                        checked = verify(core, with: verifier, session: model, acoustic: russian, maxTokens: 96, context: "", language: nil)
                    }
                    if checked.language?.lowercased() == "russian" {
                        if !model.keepPrimaryResident && model.isVerifierLoaded && self.cachedPrimary(wide) == nil {
                            deferredPrimaryRevisions.append((index: index, apply: {
                                let widePrimary = self.primaryGenerate(wide, model: model, caller: "glossary-clause")
                                let accepted = clause.revisedText(isolated: checked.text, language: checked.language, acoustic: heard,
                                    interval: (start - lower)..<(end - lower), widePrimary: widePrimary)
                                if collectDiagnostics {
                                    self.contextDiagnostics.append(["kind": "glossary-clause", "start": String(segment.start), "source": segment.text,
                                        "isolated": checked.text, "independent": heard.text, "widePrimary": widePrimary,
                                        "candidate": accepted ?? ""])
                                }
                                guard let accepted else { return nil }
                                let final = accepted == "Неразборчиво" ? accepted : self.spokenVocabulary.apply(to: accepted)
                                return (final, false)
                            }))
                        } else {
                            let widePrimary = self.primaryGenerate(wide, model: model, caller: "glossary-clause")
                            let accepted = clause.revisedText(isolated: checked.text, language: checked.language, acoustic: heard,
                                interval: (start - lower)..<(end - lower), widePrimary: widePrimary)
                            if collectDiagnostics {
                                contextDiagnostics.append(["kind": "glossary-clause", "start": String(segment.start), "source": segment.text,
                                    "isolated": checked.text, "independent": heard.text, "widePrimary": widePrimary,
                                    "candidate": accepted ?? ""])
                            }
                            if let accepted {
                                revised[index].text = accepted == "Неразборчиво" ? accepted : spokenVocabulary.apply(to: accepted)
                                revised[index].independentRecognitionLanguage = false
                            }
                        }
                    }
                    try await pace(performance, after: began)
                    try Task.checkCancellation()
                    if revised[index].text != segment.text { continue }
                }
            }
            if let anchor = snapshot.shortReplyAnchor(for: segment, vocabulary: vocabulary) {
                let start = segment.start - offset
                if let isolated = try? self.contextSamples(url, start: start, end: segment.end - offset),
                   let heard = acousticRecognition(isolated, using: russian, session: model, caller: "short-isolated"), (1...3).contains(RussianRecognition.words(heard.text).count),
                   let wide = try? self.contextSamples(url, start: start - 0.35, end: anchor.end - offset), !wide.isEmpty {
                    let began = ContinuousClock.now
                    let verifier = try await loadContextVerifier()
                    func readAnchor(_ clip: [Float]) throws -> STTOutput {
                        try Task.checkCancellation()
                        return verify(clip, with: verifier, session: model, acoustic: russian, maxTokens: 128,
                                      context: "", language: nil)
                    }
                    let checked = try readAnchor(wide)
                    var accepted: String?
                    if let candidate = anchor.candidate(isolated: heard.text, wide: checked.text, language: checked.language),
                       let earlier = try? self.contextSamples(url, start: anchor.start - offset, end: segment.end - offset + 0.25),
                       !earlier.isEmpty {
                        if model.memoryPolicy.isConstrained {
                            try await paceClip(performance, after: began)
                        }
                        let prior = try readAnchor(earlier)
                        if anchor.confirmsPreceding(candidate, wide: prior.text, language: prior.language) { accepted = candidate }
                    }
                    if collectDiagnostics {
                        contextDiagnostics.append(["kind": "short-reply-anchor", "start": String(segment.start),
                            "source": segment.text, "independent": heard.text, "reread": checked.text,
                            "language": checked.language ?? "", "candidate": accepted ?? ""])
                    }
                    try await pace(performance, after: began)
                    if let accepted { revised[index].text = accepted; continue }
                }
            }
            // A brief interruption can be wholly contained in another turn
            // on the same track. In that case the original decode has no room
            // for padding. Verify the word itself before using either margin.
            if let overlap = snapshot.overlappingWord(for: segment, vocabulary: vocabulary) {
                let start = segment.start - offset, end = segment.end - offset
                let margin = RecognitionContext.OverlappingWord.padding
                if start >= margin,
                   let core = try? self.contextSamples(url, start: start, end: end),
                   let padded = try? self.contextSamples(url, start: start - margin, end: end + margin),
                   !core.isEmpty, padded.count >= core.count + Int(2 * margin * 16000) - 2,
                   let exact = acousticRecognition(core, using: russian, session: model, caller: "overlap-word-core"), let wide = acousticRecognition(padded, using: russian, session: model, caller: "overlap-word-wide"),
                   let word = overlap.acousticWord(core: exact.text, padded: wide.text) {
                    let began = ContinuousClock.now
                    let verifier = try await loadContextVerifier()
                    func reread(_ samples: [Float]) async throws -> String? {
                        func generate(_ language: String?) async throws -> STTOutput {
                            try Task.checkCancellation()
                            let verifyStarted = ContinuousClock.now
                            let out = verify(samples, with: verifier, session: model, acoustic: russian, maxTokens: 96,
                                             context: "", language: language)
                            if model.memoryPolicy.isConstrained {
                                try await paceClip(performance, after: verifyStarted)
                            }
                            return out
                        }
                        let detected = try await generate(nil)
                        guard !overlap.confirmsSource(detected.text) else { return nil }
                        if detected.language?.lowercased() == "russian" { return detected.text }
                        return try await generate("Russian").text
                    }
                    let narrow = try await reread(core)
                    let wider = narrow.map(RussianRecognition.words) == [word] ? try await reread(padded) : nil
                    let accepted = overlap.confirmedText(word: word, core: narrow ?? "", padded: wider ?? "")
                    if collectDiagnostics {
                        contextDiagnostics.append(["kind": "overlapping-word", "start": String(segment.start),
                            "source": segment.text, "coreAcoustic": exact.text, "paddedAcoustic": wide.text,
                            "coreVerifier": narrow ?? "", "paddedVerifier": wider ?? "", "candidate": accepted ?? ""])
                    }
                    try await pace(performance, after: began)
                    if let accepted { revised[index].text = accepted; continue }
                }
            }
            let (neighbors, vocabulary, extraVocabularyTerms) = measureRecognition("contextVocabulary") {
                let neighbors = snapshot.neighbors(around: segment)
                let expanded = snapshot.contextualVocabulary(
                    for: segment, independent: hypotheses[segment.id]?.text,
                    baseVocabulary: baseVocabulary, spokenVocabulary: spokenVocabulary)
                return (neighbors, expanded.vocabulary, expanded.extraTerms)
            }
            var regionSamples: [Float]?
            func readRegion() -> [Float]? {
                if let regionSamples { return regionSamples }
                let loaded = try? measureRecognition("contextPCM") {
                    try self.contextSamples(url, start: audioRange.lowerBound, end: audioRange.upperBound)
                }
                regionSamples = loaded
                return loaded
            }
            if let repair = snapshot.scriptRepair(for: segment, vocabulary: vocabulary, neighbors: neighbors) {
                let start = segment.start - offset, end = segment.end - offset
                let lower = max(0, start - 4), upper = end + 2
                if let wide = try? self.contextSamples(url, start: lower, end: upper),
                   let evidence = acousticRecognition(wide, using: russian, session: model, caller: "wide-script"), !evidence.words.isEmpty,
                   let core = readRegion(), !core.isEmpty {
                    let began = ContinuousClock.now
                    let verifier = try await loadContextVerifier()
                    func autoRead(_ samples: [Float]) -> STTOutput {
                        let maxTokens = min(384, max(96, Int(Double(samples.count) / 16000 * 24)))
                        return verify(samples, with: verifier, session: model, acoustic: russian, maxTokens: maxTokens,
                                      context: "", language: nil)
                    }
                    let coreRead = autoRead(core)
                    if model.memoryPolicy.isConstrained {
                        try await paceClip(performance, after: began)
                    }
                    if !["ukrainian", "belarusian"].contains(coreRead.language?.lowercased() ?? ""),
                       !BackchannelLanguage.confirmsCyrillicSource(original: segment.text, reread: coreRead.text, language: coreRead.language) {
                        try Task.checkCancellation()
                        // An independently framed multilingual read reduces a shared
                        // boundary's influence on clipped letter names.
                        let checkAudio = repair.terms.isEmpty || !repair.scriptMismatch ? wide
                            : (try? self.contextSamples(url, start: max(0, start - 3.7), end: end + 1.3)) ?? wide
                        let checkStarted = ContinuousClock.now
                        let check = autoRead(checkAudio)
                        if model.memoryPolicy.isConstrained {
                            try await paceClip(performance, after: checkStarted)
                        }
                        // The padded clip and both wide reads can absorb a neighbor's
                        // ending. Isolate exactly the same turn as the first pass.
                        var isolated: STTOutput?
                        if repair.scriptMismatch, repair.terms.isEmpty,
                           let range = SpeechCoverage.unpaddedShortTurn(start: start - audioRange.lowerBound,
                               duration: duration, sampleCount: core.count, includeAlreadyIsolated: true) {
                            isolated = range.count == core.count ? coreRead : autoRead(Array(core[range]))
                        }
                        let interval = (start - lower)..<(end - lower)
                        if !model.keepPrimaryResident && model.isVerifierLoaded && self.cachedPrimary(wide) == nil
                            && (!repair.scriptMismatch || !repair.terms.isEmpty) {
                            let isolatedSnapshot = isolated
                            deferredPrimaryRevisions.append((index: index, apply: {
                                let primary = self.primaryGenerate(wide, model: model, caller: "wide-script-split")
                                let candidate = repair.revised(acoustic: evidence, target: interval,
                                    primary: primary, verifier: check.text, language: check.language,
                                    isolated: isolatedSnapshot.map { ($0.text, $0.language) })
                                if collectDiagnostics {
                                    self.contextDiagnostics.append(["kind": "wide-script", "start": String(segment.start),
                                        "source": segment.text, "independent": evidence.text, "primary": primary,
                                        "reread": check.text, "language": check.language ?? "",
                                        "isolated": isolatedSnapshot?.text ?? "",
                                        "isolatedLanguage": isolatedSnapshot?.language ?? "", "candidate": candidate ?? ""])
                                }
                                return candidate.map { ($0, nil) }
                            }))
                        } else {
                            let primary = self.primaryGenerate(wide, model: model, caller: "wide-script")
                            var candidate = repair.revised(acoustic: evidence, target: interval,
                                primary: primary, verifier: check.text, language: check.language,
                                isolated: isolated.map { ($0.text, $0.language) }, confirmWord: { range in
                                    guard let clip = SpeechCoverage.unpaddedTurn(start: range.lowerBound,
                                        duration: range.upperBound - range.lowerBound, sampleCount: wide.count,
                                        minimumPadding: 0) else { return nil }
                                    let local = autoRead(Array(wide[clip]))
                                    return (local.text, local.language)
                                })
                            let partial = candidate.map(ParakeetRecognitionPolicy.hasDistinctCyrillicLetters) ?? false
                            if (candidate == nil || partial), repair.scriptMismatch, repair.terms.isEmpty,
                               let range = SpeechCoverage.unpaddedTurn(start: start - audioRange.lowerBound,
                                   duration: duration, sampleCount: core.count, minimumPadding: 0) {
                                let sameAudio = range.count == core.count
                                lazy var clip = sameAudio ? core : Array(core[range])
                                var exactReading = scriptReadings[segment.id]
                                func readExact() -> IsolatedScriptReading? {
                                    if let exactReading { return exactReading }
                                    guard let heard = acousticRecognition(clip, using: russian, session: model, caller: "wide-script-exact") else { return nil }
                                    let decoded = isolated ?? (sameAudio ? coreRead : autoRead(clip))
                                    exactReading = IsolatedScriptReading(acoustic: heard, verifier: decoded.text, language: decoded.language)
                                    return exactReading
                                }
                                lazy var exactPrimary = self.primaryGenerate(clip, model: model, caller: "wide-script-exact")
                                let previous = candidate
                                candidate = repair.timedFragments(acoustic: evidence, target: interval,
                                    primary: primary, verifier: check.text, language: check.language,
                                    exact: readExact, exactPrimary: { exactPrimary })
                                if candidate == nil {
                                    candidate = repair.timedCompound(acoustic: evidence, target: interval, primary: primary,
                                        verifier: check.text, language: check.language, exact: readExact, bounded: { range in
                                            guard let clip = SpeechCoverage.unpaddedTurn(start: range.lowerBound,
                                                duration: range.upperBound - range.lowerBound, sampleCount: wide.count,
                                                minimumPadding: 0) else { return nil }
                                            let samples = Array(wide[clip])
                                            guard let heard = acousticRecognition(samples, using: russian, session: model, caller: "bounded-compound") else { return nil }
                                            let local = autoRead(samples)
                                            let other = self.primaryGenerate(samples, model: model, caller: "bounded-compound")
                                            if collectDiagnostics {
                                                contextDiagnostics.append(["kind": "bounded-compound", "start": String(segment.start),
                                                    "from": String(range.lowerBound + lower), "to": String(range.upperBound + lower),
                                                    "independent": heard.text, "primary": other, "reread": local.text,
                                                    "language": local.language ?? ""])
                                            }
                                            return (heard.text, other, local.text, local.language)
                                        })
                                }
                                if candidate == nil {
                                    candidate = previous ?? repair.timedPrefix(acoustic: evidence, target: interval,
                                        primary: primary, verifier: check.text, language: check.language, exact: readExact,
                                        exactPrimary: { exactPrimary }, trimmedPrimary: { boundary in
                                            let end = min(clip.count, Int((boundary * 16_000).rounded()))
                                            guard end > 0, end < clip.count else { return nil }
                                            return self.primaryGenerate(Array(clip[..<end]), model: model, caller: "trimmed-primary")
                                        }, boundedVerifier: (coreRead.text, coreRead.language))
                                }
                            }
                            if collectDiagnostics {
                                contextDiagnostics.append(["kind": "wide-script", "start": String(segment.start),
                                    "source": segment.text, "independent": evidence.text, "primary": primary,
                                    "reread": check.text, "language": check.language ?? "", "isolated": isolated?.text ?? "",
                                    "isolatedLanguage": isolated?.language ?? "", "candidate": candidate ?? ""])
                            }
                            if let candidate { revised[index].text = candidate }
                        }
                    }
                    try await pace(performance, after: began)
                    try Task.checkCancellation()
                    if revised[index].text != segment.text { continue }
                }
            }
            if duration < 2 {
                guard RecognitionContext.isWordRichShortTurn(segment.text, duration: duration),
                      let samples = readRegion(),
                      let heard = hypotheses[segment.id]?.text ?? acousticRecognition(samples, using: russian, session: model, caller: "word-rich-short")?.text,
                      (4...6).contains(RussianRecognition.words(heard).count),
                      RussianRecognition.words(heard) != RussianRecognition.words(segment.text) else { continue }
                let hints = spokenVocabulary.relevantTerms(in: [segment.text, heard])
                for prompt in (hints.isEmpty ? [""] : [hints, ""]) {
                    try Task.checkCancellation()
                    let verifier = try await loadContextVerifier()
                    let shortStarted = ContinuousClock.now
                    let output = RecognitionPromptEcho.decode(context: prompt, vocabulary: prompt, text: { $0.text }) {
                        let prompt = $0
                        return verify(samples, with: verifier, session: model, acoustic: russian, maxTokens: 96,
                                      context: prompt, language: "Russian")
                    }
                    if model.memoryPolicy.isConstrained {
                        try await paceClip(performance, after: shortStarted)
                    }
                    let candidate = spokenVocabulary.apply(to: output.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    if collectDiagnostics {
                        contextDiagnostics.append(["start": String(segment.start), "kind": "short-turn",
                            "source": segment.text, "independent": heard, "candidate": candidate])
                    }
                    if let accepted = RecognitionContext.wordRichShortTurn(original: segment.text, candidate: candidate,
                            corroboration: heard, duration: duration, vocabulary: vocabulary) {
                        revised[index].text = accepted
                        if collectDiagnostics {
                            contextDiagnostics.append(["start": String(segment.start), "kind": "accepted",
                                "source": segment.text, "candidate": accepted])
                        }
                        break
                    }
                }
                continue
            }
            let independent = hypotheses[segment.id]?.text
            if let independent, let word = snapshot.recurringWord(for: segment, independent: independent, vocabulary: vocabulary),
               let samples = readRegion(), !samples.isEmpty {
                let began = ContinuousClock.now
                try Task.checkCancellation()
                let verifier = try await loadContextVerifier()
                let tokens = min(384, max(40, Int(Double(samples.count) / 16000 * 12) + 16))
                let output = verify(samples, with: verifier, session: model, acoustic: russian, maxTokens: tokens,
                                    context: "", language: nil)
                try await pace(performance, after: began)
                try Task.checkCancellation()
                if let confirmed = word.confirmedText(language: output.language, reread: output.text) {
                    revised[index].text = confirmed
                    if collectDiagnostics {
                        contextDiagnostics.append(["kind": "recurring-word", "start": String(segment.start),
                            "source": segment.text, "independent": independent, "candidate": confirmed])
                    }
                    continue
                }
            }
            // Lexical disagreements at the region's first/last words have no
            // glossary term and no second text anchor. Re-listen without a
            // prompt, then require exact agreement with the other recognizer.
            if duration <= 12, let independent,
               RecognitionConsensus.hasBoundaryDisagreement(original: segment.text,
                    corroboration: independent, vocabulary: vocabulary),
               let samples = readRegion(),
               !samples.isEmpty {
                let boundaryBegan = ContinuousClock.now
                try Task.checkCancellation()
                let maxTokens = min(384, max(40, Int(Double(samples.count) / 16000 * 12) + 16))
                let verifier = try await loadContextVerifier()
                let output = verify(samples, with: verifier, session: model, acoustic: russian, maxTokens: maxTokens,
                                    context: "", language: "Russian")
                let candidate = spokenVocabulary.apply(to: output.text.trimmingCharacters(in: .whitespacesAndNewlines))
                if collectDiagnostics {
                    contextDiagnostics.append(["start": String(segment.start), "kind": "boundary-consensus",
                        "source": segment.text, "independent": independent, "candidate": candidate])
                }
                let phrases = RecognitionConsensus.hasBoundaryOnsetShape(original: segment.text, corroboration: independent)
                    ? snapshot.establishedPhrases(around: segment) : []
                var expandedEvidence: String?
                if RecognitionConsensus.needsBoundaryOnsetVerification(original: segment.text,
                    corroboration: independent, vocabulary: vocabulary, establishedPhrases: phrases),
                   let expanded = try? self.contextSamples(url, start: max(0, audioRange.lowerBound - 1.5),
                                                          end: audioRange.upperBound + 1.5) {
                    expandedEvidence = acousticRecognition(expanded, using: russian, session: model, caller: "context-expanded")?.text
                    if collectDiagnostics {
                        contextDiagnostics.append(["start": String(segment.start), "kind": "boundary-expanded-acoustic",
                            "independent": expandedEvidence ?? ""])
                    }
                }
                try await pace(performance, after: boundaryBegan)
                try Task.checkCancellation()
                if let accepted = RecognitionConsensus.revisedBoundaryText(original: segment.text,
                    candidate: candidate, corroboration: independent, vocabulary: vocabulary,
                    establishedPhrases: phrases, expandedCorroboration: expandedEvidence) {
                    revised[index].text = accepted
                    if collectDiagnostics {
                        contextDiagnostics.append(["start": String(segment.start), "kind": "accepted",
                            "source": segment.text, "candidate": accepted])
                    }
                    continue
                }
            }
            let normalizedIndependent: String? = independent.map { spokenVocabulary.apply(to: $0) }
            let safeNormalizedForPlan: String? = {
                guard let ind = independent, let norm = normalizedIndependent,
                      !ind.contains(where: { "«»“”\"'`/\\@".contains($0) }) else { return nil }
                return norm
            }()
            let retry = measureRecognition("contextPlan") {
                snapshot.plan(for: segment, independent: independent,
                              vocabulary: baseVocabulary, spokenVocabulary: spokenVocabulary,
                              neighbors: neighbors, extraTerms: extraVocabularyTerms,
                              normalizedAcoustic: safeNormalizedForPlan)
            }
            let tailDiffers = independent.map {
                RussianRecognition.words($0).suffix(3) != RussianRecognition.words(segment.text).suffix(3)
            } ?? false
            let retryTouchesTail = retry?.touchesTrailingWords(in: segment.text, corroboration: independent, trailingCount: 3) ?? false
            let continuation = (retryTouchesTail || (segment.end - segment.start >= 12 && tailDiffers))
                ? snapshot.continuation(after: segment) : nil
            guard retry != nil || continuation != nil else {
                if collectDiagnostics { contextDiagnostics.append(["start": String(segment.start), "kind": "no-plan"]) }
                continue
            }
            // Reuse the first pass's padded interval. A failed optional reread preserves that pass.
            guard let samples = readRegion(), !samples.isEmpty else { continue }
            let acoustic = hypotheses[segment.id] ?? acousticRecognition(samples, using: russian, session: model, caller: "context-segment")
            let acousticNormalized: String? = (acoustic?.text == independent ? normalizedIndependent : nil)
                ?? acoustic.map { spokenVocabulary.apply(to: $0.text) }
            let began = ContinuousClock.now
            var lastCandidate = ""
            var lastDecodeClean = true
            func decode(_ prompt: String, samples: [Float], retry: RecognitionContext.Retry,
                        applyVocabulary: Bool = true, maxTokensLimit: Int? = nil) async throws -> String {
                let verifier = try await loadContextVerifier()
                let decodeStarted = ContinuousClock.now
                let maxTokens = maxTokensLimit ?? min(384, max(40, Int(Double(samples.count) / 16000 * 12) + 16))
                var lastOutput: STTOutput?
                func generate(_ context: String) throws -> STTOutput {
                    try Task.checkCancellation()
                    let out = verify(samples, with: verifier, session: model, acoustic: russian, maxTokens: maxTokens,
                                     context: context, language: "Russian")
                    lastOutput = out
                    return out
                }
                let result = try RecognitionPromptEcho.decode(context: prompt, vocabulary: retry.hints,
                    text: { $0.text }, generate: generate)
                // Neighboring speech is also a prompt, never a substitute for
                // this region's audio. Recover by decoding without it once.
                let finalOutput = !prompt.isEmpty && retry.isNeighborEcho(result.text) ? try generate("") : (lastOutput ?? result)
                let text = finalOutput.text
                let isTruncated = finalOutput.generationTokens >= maxTokens
                let isEchoed = RecognitionPromptEcho.isEcho(text, context: prompt, vocabulary: retry.hints)
                lastDecodeClean = !isTruncated && !isEchoed
                if model.memoryPolicy.isConstrained {
                    try await paceClip(performance, after: decodeStarted)
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return applyVocabulary ? spokenVocabulary.apply(to: trimmed) : trimmed
            }
            func consider(_ samples: [Float], evidence: RecognitionAcousticResult?, source: String,
                          retry: RecognitionContext.Retry, prompt: String, kind: String,
                          maxTokensLimit: Int? = nil) async throws -> String? {
                let candidate = try await decode(prompt, samples: samples, retry: retry, maxTokensLimit: maxTokensLimit)
                lastCandidate = candidate
                if collectDiagnostics {
                    contextDiagnostics.append(["start": String(segment.start), "track": name, "source": source,
                        "independent": evidence?.text ?? "", "hints": retry.hints, "kind": kind, "candidate": candidate])
                }
                let raw = evidence?.text
                if let revised = RecognitionContext.revisedText(original: source, candidate: candidate,
                    corroboration: raw, retry: retry, vocabulary: vocabulary) {
                    return revised
                }
                guard let raw else { return nil }
                let canonical = (raw == acoustic?.text ? acousticNormalized : nil) ?? spokenVocabulary.apply(to: raw)
                if canonical != raw, let revised = RecognitionContext.revisedText(original: source, candidate: candidate,
                    corroboration: canonical, retry: retry, vocabulary: vocabulary, rawCorroboration: raw) {
                    return revised
                }
                if let revised = RecognitionContext.revisedAnchoredDictionaryText(original: source, candidate: candidate,
                    corroboration: raw, retry: retry, vocabulary: vocabulary) {
                    return revised
                }
                return canonical == raw ? nil : RecognitionContext.revisedAnchoredDictionaryText(original: source, candidate: candidate,
                    corroboration: canonical, retry: retry, vocabulary: vocabulary, rawCorroboration: raw)
            }
            func focused(_ samples: [Float], evidence: RecognitionAcousticResult?, retry: RecognitionContext.Retry,
                         kind: String, windows: [RecognitionAudioFocus.Window]) async throws
                         -> (revised: String?, probes: [RecognitionAudioFocus.Probe], clean: Bool) {
                guard let evidence else { return (nil, [], false) }
                if collectDiagnostics {
                    contextDiagnostics.append(["start": String(segment.start), "kind": kind + "-windows",
                        "timedWords": String(evidence.words.count), "targets": windows.map { String(segment.text[$0.target]) }.joined(separator: " | "),
                        "ranges": windows.map { "\($0.audioRange.lowerBound)..<\($0.audioRange.upperBound)" }.joined(separator: ", ")])
                }
                var approved: [String] = []
                var probes: [RecognitionAudioFocus.Probe] = []
                var focusClean = true
                var remaining = Double(samples.count) / 16000 * 0.70
                probe: for window in windows {
                    let range = window.audioRange
                    let length = range.upperBound - range.lowerBound
                    guard length <= remaining else { break }
                    remaining -= length
                    try Task.checkCancellation()
                    let lower = max(0, min(samples.count, Int(range.lowerBound * 16000)))
                    let upper = max(lower, min(samples.count, Int(range.upperBound * 16000)))
                    guard upper > lower else { continue }
                    let before = approved.count
                    var cropCandidate: String?
                    defer {
                        let changedTarget = approved.dropFirst(before).contains {
                            RecognitionAudioFocus.revision($0, changes: window.target, in: segment.text)
                        }
                        probes.append(.init(target: window.target, candidate: cropCandidate, revisedTarget: changedTarget))
                    }
                    let clip = Array(samples[lower..<upper])
                    let needsFreshCropAcoustic = retry.hasLatinInitialismTerm || retry.hasEstablishedTerms
                    let heard: RecognitionAcousticResult? = needsFreshCropAcoustic
                        ? acousticRecognition(clip, using: russian, session: model, caller: "context-crop")
                        : evidence
                    if let heard, let joined = RecognitionContext.reconcileObservedInitialismBoundary(
                        original: segment.text, independent: heard.text, retry: retry, vocabulary: vocabulary) {
                        if collectDiagnostics {
                            contextDiagnostics.append(["start": String(segment.start), "kind": kind + "-boundary",
                                "source": segment.text, "independent": heard.text, "candidate": joined])
                        }
                        approved.append(joined)
                        continue probe
                    }
                    var cropApproved = false
                    let focusCropMaxTokens = min(64, max(32, Int(length * 12) + 8))
                    if let revised = try await consider(clip, evidence: heard, source: segment.text, retry: retry, prompt: retry.hints, kind: kind, maxTokensLimit: focusCropMaxTokens) {
                        approved.append(revised)
                        cropApproved = true
                    }
                    focusClean = focusClean && lastDecodeClean
                    cropCandidate = lastCandidate
                    if let revised = RecognitionContext.revisedAnchoredDictionaryText(original: segment.text,
                        candidate: lastCandidate, corroboration: evidence.text, retry: retry, vocabulary: vocabulary) {
                        approved.append(revised)
                        cropApproved = true
                        if collectDiagnostics {
                            contextDiagnostics.append(["start": String(segment.start), "kind": kind + "-anchored-dictionary",
                                "source": segment.text, "candidate": revised, "independent": evidence.text])
                        }
                    }
                    if let revised = RecognitionContext.revisedAnchoredDictionaryText(original: segment.text,
                        candidate: evidence.text, corroboration: lastCandidate, retry: retry, vocabulary: vocabulary,
                        candidateFromIndependentAudio: true) {
                        approved.append(revised)
                        cropApproved = true
                        if collectDiagnostics {
                            contextDiagnostics.append(["start": String(segment.start), "kind": kind + "-independent-dictionary",
                                "source": segment.text, "candidate": revised, "independent": evidence.text])
                        }
                    }
                    // Either acoustic model can supply the exact glossary
                    // spelling. When the independent model hears an already
                    // established term, corroborate it with an unprompted
                    // reread, rather than requiring Qwen to spell it first.
                    if let heard {
                        let canonical = (heard.text == acoustic?.text ? acousticNormalized : nil) ?? spokenVocabulary.apply(to: heard.text)
                        if retry.hasEstablishedAcousticTerm(in: canonical) {
                            let rawUnprompted = try await decode("", samples: clip, retry: retry, applyVocabulary: false)
                            let unprompted = spokenVocabulary.apply(to: rawUnprompted)
                            if collectDiagnostics {
                                contextDiagnostics.append(["start": String(segment.start), "kind": kind + "-independent",
                                    "source": segment.text, "candidate": canonical, "independent": unprompted])
                            }
                            if let revised = RecognitionContext.revisedText(original: segment.text, candidate: canonical,
                                corroboration: unprompted, retry: retry, vocabulary: vocabulary,
                                rawCorroboration: unprompted == rawUnprompted ? nil : rawUnprompted) {
                                approved.append(revised)
                                cropApproved = true
                            }
                        }
                    }
                    if cropApproved { continue probe }
                    let checkEnding = retry.canDisambiguateInitialismEnding(in: segment.text)
                    let checkBoundary = retry.canProbePhoneticBoundary(in: segment.text, corroboration: evidence.text)
                    if checkEnding {
                        let candidate = lastCandidate
                        var unprompted: [String] = []
                        var expandedProbe: [Float]?
                        for margin in [0.0, 1.25] {
                            let a = max(0, Int((range.lowerBound - margin) * 16000))
                            let b = min(samples.count, Int((range.upperBound + margin) * 16000))
                            if margin > 0, a == lower, b == upper { continue }
                            let probeSamples = Array(samples[a..<b])
                            if margin > 0 { expandedProbe = probeSamples }
                            let probe = try await decode("", samples: probeSamples, retry: retry, applyVocabulary: false)
                            unprompted.append(probe)
                            if collectDiagnostics {
                                contextDiagnostics.append(["start": String(segment.start), "kind": kind + "-unprompted",
                                    "margin": String(margin), "candidate": probe, "source": segment.text])
                            }
                        }
                        if checkEnding, unprompted.count == 2 {
                            var disambiguated = RecognitionContext.disambiguateInitialismEnding(
                                original: segment.text, candidate: candidate, unprompted: unprompted,
                                retry: retry, vocabulary: vocabulary)
                            if disambiguated == nil, let expandedProbe {
                                let expandedCandidate = try await decode(retry.hints, samples: expandedProbe, retry: retry)
                                if collectDiagnostics {
                                    contextDiagnostics.append(["start": String(segment.start), "kind": kind + "-expanded",
                                        "source": segment.text, "candidate": expandedCandidate])
                                }
                                disambiguated = RecognitionContext.disambiguateInitialismEnding(
                                    original: segment.text, candidate: expandedCandidate, unprompted: unprompted,
                                    retry: retry, vocabulary: vocabulary)
                            }
                            if let disambiguated {
                                if collectDiagnostics {
                                    contextDiagnostics.append(["start": String(segment.start), "kind": "contextual-spelling",
                                        "source": segment.text, "candidate": disambiguated])
                                }
                                approved.append(disambiguated)
                                continue probe
                            }
                        }
                    }
                    if checkBoundary, let heard {
                        let a = max(0, lower - 4_800), b = min(samples.count, upper + 4_800)
                        if a > 0 || b < samples.count {
                            let wide = try await decode("", samples: samples, retry: retry, applyVocabulary: false)
                            let narrow = try await decode("", samples: Array(samples[a..<b]), retry: retry, applyVocabulary: false)
                            if collectDiagnostics {
                                contextDiagnostics.append(["start": String(segment.start), "kind": "phonetic-boundary-unprompted",
                                    "source": segment.text, "independent": heard.text, "candidate": wide, "narrow": narrow])
                            }
                            let observed = RecognitionContext.reconcileObservedInitialismBoundary(original: wide,
                                independent: heard.text, retry: retry, vocabulary: vocabulary) ?? wide
                            if let boundary = RecognitionContext.revisedText(original: segment.text, candidate: observed,
                                corroboration: heard.text, retry: retry, vocabulary: vocabulary, boundaryEvidence: [observed, narrow])
                                ?? RecognitionContext.reconcilePhoneticBoundary(original: segment.text, corroboration: heard.text,
                                    unprompted: [wide, narrow], retry: retry, vocabulary: vocabulary) {
                                approved.append(boundary)
                                continue probe
                            }
                        }
                    }
                    if let heard, !heard.text.isEmpty {
                        let hyp = spokenVocabulary.promptHypothesis(heard.text)
                        let hypFolded = hyp.lowercased().replacingOccurrences(of: "ё", with: "е")
                        let lastFolded = lastCandidate.lowercased().replacingOccurrences(of: "ё", with: "е")
                        let addsMissingTerm = hyp != retry.hints && retry.plannedTerms.contains { term in
                            RecognitionVocabulary.contains(term, in: hyp, foldedText: hypFolded)
                                && !RecognitionVocabulary.contains(term, in: lastCandidate, foldedText: lastFolded)
                        }
                        if addsMissingTerm {
                            let prompt = RussianRecognition.context(vocabulary: retry.hints, hypothesis: hyp)
                            if let revised = try await consider(clip, evidence: heard, source: segment.text, retry: retry, prompt: prompt, kind: kind + "-acoustic", maxTokensLimit: focusCropMaxTokens) {
                                focusClean = focusClean && lastDecodeClean
                                approved.append(revised); continue probe
                            }
                            focusClean = focusClean && lastDecodeClean
                        }
                    }
                }
                return (RecognitionContext.mergeIndependentRevisions(original: segment.text, revisions: approved), probes, focusClean)
            }
            var accepted: String?
            if let retry {
                let clipDuration = Double(samples.count) / 16000
                let hasPhoneticBoundary = acoustic.map {
                    retry.canProbePhoneticBoundary(in: segment.text, corroboration: $0.text)
                } ?? false
                let alreadyPromptedAll: Bool = {
                    guard let prompted = verifiedPromptTerms[segment.id], !prompted.isEmpty,
                          !retry.hasEndingSites, !hasPhoneticBoundary,
                          !retry.hasLearnedHints, !retry.hasAcronymNearMisses else {
                        return false
                    }
                    return retry.plannedTerms.allSatisfy { prompted.contains($0.lowercased()) }
                }()
                let focusTargets: [Range<String.Index>] = (acoustic != nil)
                    ? retry.targetSpans(in: segment.text, corroboration: acousticNormalized ?? "")
                    : []
                let focusWindows: [RecognitionAudioFocus.Window]
                if let acoustic, !focusTargets.isEmpty {
                    let projected = spokenVocabulary.projectedAcoustic(acoustic, canonicalText: acousticNormalized)
                    focusWindows = RecognitionAudioFocus.windows(original: segment.text, targets: focusTargets,
                                                                words: projected.words, duration: clipDuration)
                } else {
                    focusWindows = []
                }
                let focusSeconds = focusWindows.reduce(0.0) { $0 + $1.audioRange.upperBound - $1.audioRange.lowerBound }
                let allowFocusFirst = !alreadyPromptedAll || duration >= 8.0 || retry.hasEndingSites || hasPhoneticBoundary
                let preferFocusFirst = allowFocusFirst && duration >= 3.2 && !focusWindows.isEmpty && focusSeconds <= clipDuration * 0.65
                if preferFocusFirst {
                    let focusOutcome = try await focused(samples, evidence: acoustic, retry: retry, kind: "focus",
                                                         windows: focusWindows)
                    accepted = focusOutcome.revised
                    if accepted != nil {
                        performanceDiagnostics?["contextFocusHitFirst", default: 0] += 1
                    }
                    if !hasPhoneticBoundary, !retry.hasEndingSites,
                       focusOutcome.clean,
                       RecognitionAudioFocus.coversAll(focusTargets, with: focusOutcome.probes, original: segment.text) {
                        performanceDiagnostics?["contextFocusSkippedFull", default: 0] += 1
                    } else if !alreadyPromptedAll || retry.hasEndingSites || hasPhoneticBoundary {
                        let full = try await consider(samples, evidence: acoustic, source: segment.text, retry: retry,
                                                      prompt: retry.hints, kind: "hints")
                        accepted = RecognitionContext.mergeIndependentRevisions(
                            original: segment.text, revisions: [accepted, full].compactMap { $0 })
                    }
                } else {
                    if !alreadyPromptedAll {
                        accepted = try await consider(samples, evidence: acoustic, source: segment.text, retry: retry,
                                                prompt: retry.hints, kind: "hints")
                    }
                    if accepted == nil {
                        let allowFocus = !alreadyPromptedAll || duration >= 8.0
                        if allowFocus, !focusWindows.isEmpty {
                            accepted = try await focused(samples, evidence: acoustic, retry: retry, kind: "focus",
                                                         windows: focusWindows).revised
                        }
                    }
                }
            }
            if accepted == nil, let continuation {
                let end = min(continuation.segment.end - offset, continuation.segment.start - offset + 3.5)
                if end > audioRange.upperBound + 0.2,
                   let expanded = try? self.contextSamples(url, start: audioRange.lowerBound, end: end),
                   let heard = acousticRecognition(expanded, using: russian, session: model, caller: "context-joined") {
                    var joined = segment
                    joined.text += continuation.suffix
                    let boundaryRetry = measureRecognition("contextPlan") {
                        snapshot.plan(for: joined, independent: heard.text, vocabulary: baseVocabulary,
                                      spokenVocabulary: spokenVocabulary, neighbors: neighbors,
                                      extraTerms: extraVocabularyTerms)
                    }
                    if let boundaryRetry,
                       boundaryRetry.containsTermInTail(spokenVocabulary.apply(to: heard.text), trailingWords: 12) {
                        let replacement = try await consider(expanded, evidence: heard, source: joined.text, retry: boundaryRetry,
                                                       prompt: boundaryRetry.hints, kind: "right-anchor")
                        accepted = replacement.flatMap(continuation.splice)
                            ?? RecognitionContext.revisedAcrossBoundary(original: segment.text, candidate: lastCandidate,
                                corroboration: heard.text, continuation: continuation, retry: boundaryRetry, vocabulary: vocabulary)
                    }
                }
            }
            if let accepted {
                revised[index].text = accepted
                if collectDiagnostics { contextDiagnostics.append(["start": String(segment.start), "kind": "accepted", "source": segment.text, "candidate": accepted]) }
            }
            let doneFraction = segmentFraction(index + 1)
            let nextFraction = segmentFraction(min(index + 2, segments.count))
            lastReportedIndex = index
            lastWorkAtIndex = nil
            await progress(doneFraction, progressScale.ceiling(from: doneFraction, stepEnd: nextFraction, stageRange: mainContextRange),
                           Lfmt("Уточняю по контексту · %@", timecode(segment.start)))
            try await pace(performance, after: began)
        }
        var returnedDeferredPrimary: [DeferredContextualPrimaryRevision] = []
        if !deferredPrimaryRevisions.isEmpty {
            if deferFinalPrimaryBatch && !model.keepPrimaryResident {
                returnedDeferredPrimary = deferredPrimaryRevisions.map { pending in
                    DeferredContextualPrimaryRevision(
                        segmentID: segments[pending.index].id,
                        originalIndex: pending.index,
                        start: segments[pending.index].start,
                        apply: pending.apply
                    )
                }
            } else {
                if !model.keepPrimaryResident { model.releaseVerifier() }
                var appliedIndices: Set<Int> = []
                let totalDeferredPrimary = max(1, deferredPrimaryRevisions.count)
                for (offset, pending) in deferredPrimaryRevisions.enumerated() {
                    try Task.checkCancellation()
                    guard !appliedIndices.contains(pending.index) else { continue }
                    let clipStarted = ContinuousClock.now
                    let f = progressScale.interpolate(deferredContextRange, unit: Double(offset) / Double(totalDeferredPrimary))
                    let nextF = progressScale.interpolate(deferredContextRange, unit: Double(offset + 1) / Double(totalDeferredPrimary))
                    await progress(f, progressScale.ceiling(from: f, stepEnd: nextF, stageRange: deferredContextRange),
                                   Lfmt("Уточняю по контексту · %@", timecode(segments[pending.index].start)))
                    if let update = pending.apply() {
                        appliedIndices.insert(pending.index)
                        revised[pending.index].text = update.text
                        if let independent = update.independentLanguage {
                            revised[pending.index].independentRecognitionLanguage = independent
                        }
                    }
                    if model.memoryPolicy.isConstrained {
                        drainMemoryPressureCacheFlush()
                        try await paceClip(performance, after: clipStarted)
                    }
                }
            }
        }
        if start < segments.count {
            if let checkpoint {
                for idx in start..<segments.count {
                    checkpoint.recordRevisionUpdate(segment: segments[idx], text: revised[idx].text)
                }
            }
            try await saveRevision(through: segments.count - 1, force: true)
        }
        try Task.checkCancellation()
        await progress(contextRange.upperBound, contextRange.upperBound, L("Уточняю по контексту"))
        return (revised, returnedDeferredPrimary)
        } catch is ParakeetRecognitionSession.VerifierUnavailable {
            return (revised, [])
        }
    }

    private static func slicedSpeechRegions(from globalRegions: [VoiceRegion], in windowRange: Range<Int>,
                                            sampleRate: Double) -> [VoiceRegion] {
        guard !globalRegions.isEmpty, windowRange.upperBound > windowRange.lowerBound, sampleRate > 0 else {
            return []
        }
        let windowStart = Double(windowRange.lowerBound) / sampleRate
        let windowDuration = Double(windowRange.count) / sampleRate
        let windowEnd = windowStart + windowDuration
        var localRegions: [VoiceRegion] = []
        for region in globalRegions {
            if region.end <= windowStart { continue }
            if region.start >= windowEnd { break }
            let localStart = max(0, region.start - windowStart)
            let localEnd = min(windowDuration, region.end - windowStart)
            let startSample = Int((localStart * sampleRate).rounded())
            let endSample = Int((localEnd * sampleRate).rounded())
            guard endSample > startSample else { continue }
            localRegions.append(VoiceRegion(start: localStart, end: localEnd, embedding: nil))
        }
        return localRegions
    }

    private func trackReader(for url: URL) throws -> PreparedTrackReader {
        let key = url.standardizedFileURL
        if let cached = trackReaders[key] { return cached }
        let reader = try PreparedTrackReader(url: url)
        trackReaders[key] = reader
        return reader
    }

    private func contextSamples(_ url: URL, start: Double, end: Double) throws -> [Float] {
        try trackReader(for: url).samples(from: start, to: end)
    }

    private static func hasValidRussianFallbackText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !MeetingSpeechText.containsForeignLetters(trimmed),
              !ParakeetRecognitionPolicy.hasDistinctCyrillicLetters(trimmed) else { return false }
        var cyrillicWordCount = 0
        var hasCommonRussianWord = false
        for token in trimmed.precomposedStringWithCanonicalMapping.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if token.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) {
                cyrillicWordCount += 1
                if !hasCommonRussianWord {
                    let folded = token.replacingOccurrences(of: "ё", with: "е")
                    if TranscriptTerms.isCommonRussianWord(folded) {
                        hasCommonRussianWord = true
                    }
                }
                if cyrillicWordCount >= 2 && hasCommonRussianWord { return true }
            }
        }
        return false
    }

    private struct DeferredVerifier: Error {}

    private func recognize(_ samples: [Float], speechStart: Double, expandedSamples: [Float]?, model: ParakeetRecognitionSession, russian: RussianSpeechRecognizer?, vocabulary: String,
                           language: MeetingLanguage = .russian,
                           englishVocabulary: EnglishVocabulary = EnglishVocabulary(""),
                           duration: Double, isMic: Bool,
                           performance: TranscriptionPerformance? = nil,
                           diagnostic: (start: Double, track: String)? = nil,
                           saveScriptReading: (IsolatedScriptReading) -> Void = { _ in },
                           precomputedPrimary: STTOutput? = nil,
                           precomputedAcoustic: RecognitionAcousticResult? = nil,
                           allowVerifier: Bool = true,
                           collectC1: Bool = false,
                           onVerifierNeeded: () -> Void = {},
                           priorSpeakerTail: () -> String? = { nil },
                           onVerifyPaced: () -> Void = {},
                           recordPromptedTerms: ([String]) -> Void = { _ in }) async throws -> RecognizedSpeech? {
        let recognitionTiming = beginPerformanceInterval()
        defer { endPerformanceInterval(recognitionTiming, kind: "recognizeTotal") }
        let maxTokens = min(384, max(40, Int(duration * 12) + 16))
        func recordC1PreFilterSkip(_ reason: C1PreFilter) {
            if collectC1 { c1Diagnostics.preFilterSkips[reason, default: 0] += 1 }
        }
        func recordC1CropSkip(_ reason: C1CropSkipReason) {
            if collectC1 { c1Diagnostics.cropSkips[reason, default: 0] += 1 }
        }
        func recordC1CropFallback(_ reason: C1CropFallbackReason, partialSuccess: Bool) {
            if collectC1 {
                c1Diagnostics.cropFallbacks[reason, default: 0] += 1
                if partialSuccess { c1Diagnostics.cropFallbackPartialSuccessJobs += 1 }
            }
        }

        func generate(language: String?, context: String, audioSamples: [Float]? = nil,
                      promptVocabulary: String? = nil, maxTokensOverride: Int? = nil,
                      c1Reason: C1CallReason? = nil) async throws -> STTOutput {
            if !allowVerifier {
                onVerifierNeeded()
                throw DeferredVerifier()
            }
            let verifier = try await verificationModel(model, russian: russian)
            let tokenLimit = maxTokensOverride ?? maxTokens
            let verifyStarted = ContinuousClock.now
            let audio = audioSamples ?? samples
            // Padded retries and expanded windows still cover the whole turn.
            let c1IsCrop = collectC1 ? audio.count < samples.count : nil
            let c1CallReason = collectC1 ? c1Reason : nil
            var attempts = 0
            var hits = 0
            let out = try RecognitionPromptEcho.decode(context: context, vocabulary: promptVocabulary ?? vocabulary, text: { $0.text }) { prompt in
                try Task.checkCancellation()
                if collectC1 && attempts > 0 { c1Diagnostics.qwenPromptEchoRetries += 1 }
                attempts += 1
                return verify(audio, with: verifier, session: model, acoustic: russian, maxTokens: tokenLimit,
                              context: prompt, language: language, c1IsCrop: c1IsCrop, c1CallReason: c1CallReason,
                              onCacheHit: { hits += 1 })
            }
            if model.memoryPolicy.isConstrained, let performance {
                try await paceClip(performance, after: verifyStarted, cachedDecode: collectC1 && hits == attempts,
                                   collectC1: collectC1)
                onVerifyPaced()
            }
            return out
        }
        let shortMic = isMic && duration <= 1.5
        let result: STTOutput
        if let precomputedPrimary {
            result = precomputedPrimary
        } else if shortMic {
            result = try await decodeShortMicrophone(try model.primaryModel(), samples: samples)
        } else {
            let decoderSamples = AudioClipNormalization.normalizeForRecognition(samples)
            result = measureRecognition("parakeet") { model.generate(decoderSamples) }
        }
        if let diagnostic, precomputedPrimary == nil || !allowVerifier {
            contextDiagnostics.append(["kind": "primary", "engine": "parakeet-tdt-v3",
                "start": String(diagnostic.start), "track": diagnostic.track, "source": result.text])
        }
        if language == .english {
            let primaryClean = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let plan = EnglishRecognition.verificationPlan(
                primaryText: primaryClean,
                duration: duration,
                vocabulary: englishVocabulary
            ) {
                if !allowVerifier {
                    onVerifierNeeded()
                    let fallback = EnglishRecognition.isHallucinatedBoilerplate(primaryClean) ? "" : primaryClean
                    return RecognizedSpeech(text: fallback, independentLanguage: true)
                }
                if model.canVerify {
                    do {
                        if case .dictionaryNearMiss(let terms) = plan.reason {
                            recordPromptedTerms(terms)
                        }
                        let verified = try await generate(
                            language: MeetingLanguage.english.qwenLanguageName,
                            context: plan.promptContext,
                            promptVocabulary: plan.promptContext,
                            c1Reason: nil
                        )
                        let chosen = EnglishRecognition.chooseCandidate(
                            primary: primaryClean,
                            verified: verified.text,
                            verifiedLanguage: verified.language,
                            reason: plan.reason,
                            vocabulary: englishVocabulary
                        )
                        let normalized = EnglishRecognition.normalize(chosen, vocabulary: englishVocabulary)
                        guard !normalized.isEmpty else { return nil }
                        return RecognizedSpeech(text: normalized, independentLanguage: true)
                    } catch is DeferredVerifier {
                        return RecognizedSpeech(text: primaryClean, independentLanguage: true)
                    } catch is ParakeetRecognitionSession.VerifierUnavailable {
                        // Fall back cleanly to Parakeet when Qwen3-ASR is unavailable.
                    }
                }
                let fallback = EnglishRecognition.isHallucinatedBoilerplate(primaryClean) || EnglishRecognition.containsNonEnglishScript(primaryClean)
                    ? ""
                    : EnglishRecognition.normalize(primaryClean, vocabulary: englishVocabulary)
                guard !fallback.isEmpty else { return nil }
                return RecognizedSpeech(text: fallback, independentLanguage: true)
            }
            let normalized = EnglishRecognition.normalize(primaryClean, vocabulary: englishVocabulary)
            guard !normalized.isEmpty else { return nil }
            return RecognizedSpeech(text: normalized, independentLanguage: true)
        }
        // Retain the interval for the final unprompted language check even if both
        // optional verifiers are unavailable. Dropping it here would lose the turn.
        if MeetingSpeechText.containsForeignLetters(result.text) {
            let foreignAcoustic = precomputedAcoustic ?? (
                (allowVerifier || !model.memoryPolicy.prefersSequentialBatchModels)
                    ? acousticRecognition(samples, using: russian, session: model, caller: "foreign-letters")
                    : nil
            )
            if !model.canVerify, let heard = foreignAcoustic, Self.hasValidRussianFallbackText(heard.text) {
                return RecognizedSpeech(
                    text: spokenVocabulary.apply(to: heard.text),
                    independentLanguage: false,
                    acoustic: heard
                )
            }
            return RecognizedSpeech(text: result.text, independentLanguage: false, acoustic: foreignAcoustic)
        }
        var primaryText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var spellingEvidence: RecognitionAcousticResult? = precomputedAcoustic
        if RussianRecognition.needsScriptSpellingCheck(primaryText) {
            try Task.checkCancellation()
            spellingEvidence = spellingEvidence ?? acousticRecognition(samples, using: russian, session: model, caller: "script-spelling")
            if let russian, model.canVerify, RussianRecognition.isCyrillicSpeech(primaryText),
               let range = SpeechCoverage.unpaddedTurn(start: speechStart, duration: duration, sampleCount: samples.count, minimumPadding: 0) {
                let sameAudio = range.count == samples.count
                let core = sameAudio ? samples : Array(samples[range])
                let evidence = sameAudio ? spellingEvidence : (allowVerifier ? acousticRecognition(core, using: russian, session: model, caller: "script-spelling-core") : nil)
                do {
                    let reread = try await generate(language: nil, context: "", audioSamples: core, c1Reason: .earlyScriptSpelling)
                    if let evidence { saveScriptReading(.init(acoustic: evidence, verifier: reread.text, language: reread.language)) }
                    let reading = RussianRecognition.cyrillicAudioReading(original: primaryText, reread: reread.text,
                        language: reread.language, heard: evidence?.text, vocabulary: vocabulary) {
                            sameAudio ? primaryText : self.primaryGenerate(core, model: model, caller: "isolated-cyrillic")
                        }
                    if let diagnostic {
                        contextDiagnostics.append(["kind": "isolated-cyrillic", "start": String(diagnostic.start),
                            "track": diagnostic.track, "source": primaryText, "independent": evidence?.text ?? "",
                            "reread": reread.text, "language": reread.language ?? "", "decision": String(describing: reading)])
                    }
                    switch reading {
                    case .source: return RecognizedSpeech(text: primaryText, independentLanguage: true, acoustic: spellingEvidence)
                    case .russian(let corrected):
                        return RecognizedSpeech(text: primaryText, russianLexical: corrected, independentLanguage: false, acoustic: spellingEvidence)
                    case .disputed:
                        return RecognizedSpeech(text: primaryText, uncertainLanguage: true, independentLanguage: false, acoustic: spellingEvidence)
                    case nil: break
                    }
                } catch is ParakeetRecognitionSession.VerifierUnavailable {
                } catch is DeferredVerifier {
                    let fallback = BackchannelLanguage.sourceForLanguageCheck(primary: primaryText,
                        formatted: spokenVocabulary.apply(to: primaryText), duration: duration, vocabulary: vocabulary)
                    return RecognizedSpeech(text: fallback, independentLanguage: false, acoustic: spellingEvidence)
                }
            }
            if let heard = spellingEvidence?.text {
                let repair = RussianRecognition.cyrillicSpelling(original: primaryText, heard: heard, vocabulary: vocabulary)
                if let repair, repair.confirmedByRepetition {
                    primaryText = repair.text
                } else if model.canVerify {
                    let local = RussianRecognition.localScriptSpelling(original: primaryText, heard: heard, vocabulary: vocabulary)
                    if repair != nil || local != nil {
                        do {
                            let reread = try await generate(language: nil, context: "", c1Reason: .earlyScriptSpelling)
                            primaryText = repair?.confirmedText(language: reread.language, reread: reread.text)
                                ?? local?.confirmedText(language: reread.language, reread: reread.text) ?? primaryText
                        } catch is ParakeetRecognitionSession.VerifierUnavailable {
                        } catch is DeferredVerifier {
                            let fallback = BackchannelLanguage.sourceForLanguageCheck(primary: primaryText,
                                formatted: spokenVocabulary.apply(to: primaryText), duration: duration, vocabulary: vocabulary)
                            return RecognizedSpeech(text: fallback, independentLanguage: false, acoustic: spellingEvidence)
                        }
                    }
                }
            }
        }
        // Parakeet does not detect language. Its echoed/default language field
        // must never force a Russian retry or suppress Russian quality checks.
        let isRussian = ParakeetRecognitionPolicy.hasRussianTextEvidence(primaryText)
        var acoustic = precomputedAcoustic ?? (isRussian ? spellingEvidence : nil)
        var text = BackchannelLanguage.sourceForLanguageCheck(primary: primaryText, formatted: spokenVocabulary.apply(to: primaryText),
            duration: duration, vocabulary: vocabulary)
        var uncertainLanguage = false
        guard text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return nil }
        if MeetingSpeechText.containsForeignLetters(text) {
            let fallbackAcoustic = acoustic ?? spellingEvidence ?? (
                (allowVerifier || !model.memoryPolicy.prefersSequentialBatchModels)
                    ? acousticRecognition(samples, using: russian, session: model, caller: "foreign-fallback")
                    : nil
            )
            if let heard = fallbackAcoustic, Self.hasValidRussianFallbackText(heard.text) {
                if !allowVerifier {
                    if model.canVerify { onVerifierNeeded() }
                    return RecognizedSpeech(
                        text: model.canVerify ? text : spokenVocabulary.apply(to: heard.text),
                        independentLanguage: false,
                        acoustic: heard
                    )
                }
                if model.canVerify {
                    do {
                        let decoded = try await generate(language: nil, context: "", c1Reason: .earlyForeignFallback)
                        let decodedText = spokenVocabulary.apply(to: decoded.text.trimmingCharacters(in: .whitespacesAndNewlines))
                        let heardText = spokenVocabulary.apply(to: heard.text.trimmingCharacters(in: .whitespacesAndNewlines))
                        let rescued: String
                        if let confirmed = MeetingRecognitionLanguage.confirmedText(
                            decodedText, corroboration: heardText, original: text, vocabulary: vocabulary) {
                            rescued = confirmed
                        } else if Self.hasValidRussianFallbackText(decodedText),
                                  decoded.language == nil || decoded.language?.lowercased() == "russian",
                                  let agreed = BackchannelLanguage.agreedRussianText(decodedText, corroboration: heardText) {
                            rescued = agreed
                        } else if decoded.language?.lowercased() == "russian" {
                            rescued = heardText
                        } else {
                            return RecognizedSpeech(text: text, independentLanguage: false, acoustic: heard)
                        }
                        return RecognizedSpeech(text: rescued, independentLanguage: false, acoustic: heard)
                    } catch is ParakeetRecognitionSession.VerifierUnavailable {
                        return RecognizedSpeech(
                            text: spokenVocabulary.apply(to: heard.text),
                            independentLanguage: false,
                            acoustic: heard
                        )
                    }
                }
                return RecognizedSpeech(
                    text: spokenVocabulary.apply(to: heard.text),
                    independentLanguage: false,
                    acoustic: heard
                )
            }
            return nil
        }
        let fillerSpelling = text.utf8.contains { (65...90).contains($0) || (97...122).contains($0) }
            ? BackchannelLanguage.russianSpelling(ofFiller: text) : nil
        var needsLexicalCheck = fillerSpelling == nil && BackchannelLanguage.shouldRecheckLexical(text, duration: duration, vocabulary: vocabulary)
        var unverifiedLanguage: Bool? { duration <= 6 && !isRussian && needsLexicalCheck ? false : nil }
        try Task.checkCancellation()
        guard model.canVerify else {
            return RecognizedSpeech(text: text, independentLanguage: unverifiedLanguage,
                acoustic: acoustic ?? (isRussian && duration >= 2
                ? acousticRecognition(samples, using: russian, session: model, caller: "unverified-russian") : nil))
        }
        do {
        if let site = RussianRecognition.formattedLatinWord(primary: primaryText, formatted: text, vocabulary: vocabulary),
           let range = SpeechCoverage.unpaddedTurn(start: speechStart, duration: duration, sampleCount: samples.count, minimumPadding: 0) {
            let sameAudio = range.count == samples.count
            let core = sameAudio ? samples : Array(samples[range])
            let cachedEntry: RecognitionAcousticResult?? = sameAudio ? .some(spellingEvidence) : self.precomputedAcoustic[AudioFingerprint(core)]
            let heard: RecognitionAcousticResult?
            if let cachedEntry {
                heard = cachedEntry
            } else if !allowVerifier && model.memoryPolicy.prefersSequentialBatchModels {
                onVerifierNeeded()
                throw DeferredVerifier()
            } else {
                heard = acousticRecognition(core, using: russian, session: model, caller: "formatted-latin")
            }
            if let heard, let proposal = site.proposal(heard: heard.text) {
                let checked = try await generate(language: nil, context: "", audioSamples: core, c1Reason: .earlyFormattedLatin)
                let candidate = proposal.confirmedText(language: checked.language, reread: checked.text)
                if let diagnostic {
                    contextDiagnostics.append(["kind": "formatted-latin-word", "start": String(diagnostic.start),
                        "source": primaryText, "formatted": text, "independent": heard.text, "reread": checked.text,
                        "language": checked.language ?? "", "candidate": candidate ?? ""])
                }
                if let candidate {
                    return RecognizedSpeech(text: candidate, acoustic: heard.offsettingWords(by: Double(range.lowerBound) / 16000))
                }
            }
        }
        // An extra group of zeros changes the amount while leaving the rest of the
        // sentence intact. Only ask the verifier when the acoustic reading is shorter.
        if RecognitionNumberMagnitude.needsVerification(primaryText),
           isRussian || RecognitionNumberMagnitude.isStandaloneCandidate(primaryText) {
            acoustic = acoustic ?? acousticRecognition(samples, using: russian, session: model, caller: "number-magnitude")
            if let heard = acoustic?.text,
               RecognitionNumberMagnitude.hasShorterReading(original: primaryText, acoustic: heard) {
                // Digits alone carry no language evidence. Let the verifier identify
                // the language before using a Russian acoustic reading for this turn.
                let reread = try await generate(language: isRussian ? "Russian" : nil, context: "", c1Reason: .earlyNumberMagnitude)
                let confirmedRussian = isRussian || reread.language?.lowercased() == "russian"
                let corrected = confirmedRussian ? RecognitionNumberMagnitude.revisedText(original: primaryText,
                    acoustic: heard, reread: reread.text) : nil
                if let diagnostic {
                    contextDiagnostics.append(["kind": "number-magnitude", "start": String(diagnostic.start),
                        "track": diagnostic.track, "source": primaryText, "independent": heard,
                        "reread": reread.text, "candidate": corrected ?? ""])
                }
                if let corrected {
                    primaryText = corrected
                    text = spokenVocabulary.apply(to: corrected)
                }
            }
        }
        if let fillerSpelling {
            // Orthography follows the conversation for these sounds. Decoder
            // disagreement may refine the reading, but cannot make a known
            // acknowledgment an unconfirmed lexical sentence.
            guard BackchannelLanguage.shouldRecheck(text, duration: duration),
                  RussianRecognition.preservesVocabulary(candidate: "", original: text, vocabulary: vocabulary),
                  russian != nil else { return RecognizedSpeech(text: text) }
            if !shortMic, BackchannelLanguage.isVocalization(text),
               let independent = acoustic,
               BackchannelLanguage.confirmsFillerSequence(original: text, reread: independent.text, corroboration: independent.text) {
                return RecognizedSpeech(text: text, acoustic: independent)
            }
            let decoded = try await generate(language: nil, context: "", c1Reason: .earlyFiller)
            guard let independent = acoustic ?? acousticRecognition(samples, using: russian, session: model, caller: "filler") else {
                return RecognizedSpeech(text: text)
            }
            if BackchannelLanguage.confirmsLatinSource(original: text, reread: decoded.text),
               !ParakeetRecognitionPolicy.hasRussianTextEvidence(independent.text)
                || !BackchannelLanguage.canVerifyAlternative(original: text, corroboration: independent.text) {
                return RecognizedSpeech(text: text)
            }
            if BackchannelLanguage.confirmsFillerSequence(original: text, reread: decoded.text, corroboration: independent.text) {
                return RecognizedSpeech(text: text, acoustic: independent)
            }
            // Residual microphone noise can produce a filler even when both
            // speech verifiers abstain. Give a quiet reply a second chance
            // with additional audio context before marking it unclear.
            if shortMic, BackchannelLanguage.hasNoSpeechEvidence(language: decoded.language,
                text: decoded.text, corroboration: independent.text) {
                let retry = expandedSamples ?? BackchannelLanguage.retryAudio(samples)
                let checked = try await generate(language: nil, context: "", audioSamples: retry, c1Reason: .earlyFiller)
                let confirmation = acousticRecognition(retry, using: russian, session: model, caller: "filler-retry")
                if BackchannelLanguage.hasNoSpeechEvidence(language: checked.language,
                    text: checked.text, corroboration: confirmation?.text) {
                    let coreSamples: [Float] = SpeechCoverage.unpaddedTurn(
                        start: speechStart, duration: duration, sampleCount: samples.count, minimumPadding: 0
                    ).map { Array(samples[$0]) } ?? samples
                    if BackchannelLanguage.shouldPreserveUnconfirmedShortFiller(
                        fillerSpelling: fillerSpelling, speechSamples: coreSamples, minimumRMS: 0.004
                    ) {
                        return RecognizedSpeech(text: text, acoustic: independent)
                    }
                    if let diagnostic {
                        contextDiagnostics.append(["kind": "short-filler-unconfirmed", "start": String(diagnostic.start),
                            "track": diagnostic.track, "source": text])
                    }
                    return RecognizedSpeech(text: "Неразборчиво", independentLanguage: false, acoustic: independent)
                }
            }
            let decodedIsSilent = decoded.language?.lowercased() == "none"
                && decoded.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            var alternative = decoded.language?.lowercased() == "russian"
                ? BackchannelLanguage.alternative(original: text, russian: spokenVocabulary.apply(to: decoded.text),
                    corroboration: independent.text, vocabulary: vocabulary) : nil
            if alternative == nil, decoded.language?.lowercased() != "russian", !decodedIsSilent,
               BackchannelLanguage.canVerifyAlternative(original: text, corroboration: independent.text) {
                if !collectC1 || BackchannelLanguage.canVerifyFillerAlternative(original: text, heard: independent.text) {
                    let checked = try await generate(language: "Russian", context: "", c1Reason: .earlyFiller)
                    alternative = BackchannelLanguage.alternative(original: text, russian: spokenVocabulary.apply(to: checked.text),
                        corroboration: independent.text, vocabulary: vocabulary)
                } else {
                    recordC1PreFilterSkip(.fillerAlternative)
                }
            }
            if let candidate = alternative,
               !BackchannelLanguage.preservesFillerSequenceLength(originalSpelling: fillerSpelling, candidate: candidate) {
                alternative = nil
            }
            if let diagnostic {
                contextDiagnostics.append(["kind": "backchannel-language", "start": String(diagnostic.start),
                    "track": diagnostic.track, "source": text, "reread": decoded.text, "independent": independent.text,
                    "language": decoded.language ?? "", "candidate": alternative ?? ""])
            }
            return RecognizedSpeech(text: text, russianBackchannel: alternative, acoustic: independent)
        }
        if !isMic, BackchannelLanguage.shouldVerifySparseLatinTurn(primaryText, duration: duration) {
            acoustic = acoustic ?? acousticRecognition(samples, using: russian, session: model, caller: "sparse-latin")
            let sourceWordCount = RussianRecognition.words(primaryText).count
            if let heard = acoustic, heard.words.count >= max(8, sourceWordCount * 2),
               let first = heard.words.first, let last = heard.words.last,
               last.start - first.start >= duration * 0.6 {
                if !collectC1 || RecognitionConsensus.canCorroborateRussianTurn(original: primaryText, corroboration: heard.text) {
                    let checked = try await generate(language: nil, context: "", c1Reason: .earlySparseLatin)
                    let candidate = BackchannelLanguage.corroboratedRussianTurn(original: primaryText,
                        language: checked.language, reread: checked.text, corroboration: heard.text, vocabulary: vocabulary)
                    if let diagnostic {
                        contextDiagnostics.append(["kind": "sparse-latin-turn", "start": String(diagnostic.start),
                            "track": diagnostic.track, "source": primaryText, "reread": checked.text,
                            "independent": heard.text, "language": checked.language ?? "", "candidate": candidate ?? ""])
                    }
                    if let candidate {
                        return RecognizedSpeech(text: spokenVocabulary.apply(to: candidate), independentLanguage: true, acoustic: heard)
                    }
                } else {
                    recordC1PreFilterSkip(.russianTurn)
                }
            }
        }
        // Parakeet can turn Russian speech into complete-looking English.
        // First protect independently heard foreign speech, then re-listen
        // with a Russian language preference and no text or vocabulary prompt.
        if BackchannelLanguage.shortMixedFragment(primaryText, duration: duration, vocabulary: vocabulary),
           let range = SpeechCoverage.unpaddedTurn(start: speechStart, duration: duration,
               sampleCount: samples.count, minimumPadding: 0) {
            let core = Array(samples[range])
            let checked = try await generate(language: nil, context: "", audioSamples: core, c1Reason: .earlyMixedFragment)
            let cached = range.count == samples.count ? spellingEvidence : nil
            let heard = cached ?? acousticRecognition(core, using: russian, session: model, caller: "mixed-fragment")
            let reading = BackchannelLanguage.mixedFragmentReading(original: primaryText, reread: checked.text,
                language: checked.language, corroboration: heard?.text)
            if let diagnostic {
                contextDiagnostics.append(["kind": "isolated-mixed-fragment", "start": String(diagnostic.start),
                    "track": diagnostic.track, "source": primaryText, "reread": checked.text,
                    "language": checked.language ?? "", "independent": heard?.text ?? "", "candidate": reading.alternative ?? ""])
            }
            return RecognizedSpeech(text: primaryText, russianLexical: reading.alternative, uncertainLanguage: reading.uncertain,
                independentLanguage: false, acoustic: heard?.offsettingWords(by: Double(range.lowerBound) / 16000))
        }
        if let index = BackchannelLanguage.mixedWordIndex(primaryText, duration: duration, vocabulary: vocabulary),
           let heard = acoustic ?? acousticRecognition(samples, using: russian, session: model, caller: "mixed-word") {
            if !collectC1 || BackchannelLanguage.canRestoreMixedWord(primary: primaryText, index: index, heard: heard.text) {
                let reread = try await generate(language: "Russian", context: "", c1Reason: .earlyMixedFragment)
                let candidate = BackchannelLanguage.restoredMixedWord(primaryText, index: index,
                    reread: reread.text, corroboration: heard.text)
                if let diagnostic {
                    contextDiagnostics.append(["kind": "mixed-word", "start": String(diagnostic.start),
                        "track": diagnostic.track, "source": primaryText, "reread": reread.text,
                        "independent": heard.text, "candidate": candidate ?? ""])
                }
                if let candidate { return RecognizedSpeech(text: primaryText, russianLexical: candidate, acoustic: heard) }
            } else {
                recordC1PreFilterSkip(.mixedWord)
            }
            if let range = SpeechCoverage.unpaddedShortTurn(start: speechStart, duration: duration, sampleCount: samples.count) {
                let core = Array(samples[range])
                if let isolated = acousticRecognition(core, using: russian, session: model, caller: "mixed-word-core") {
                    if !collectC1 || BackchannelLanguage.canRestoreMixedWord(primary: primaryText, index: index, heard: isolated.text,
                            fullCorroboration: heard.text) {
                        let checked = try await generate(language: "Russian", context: "", audioSamples: core, c1Reason: .earlyMixedFragment)
                        let recovered = BackchannelLanguage.restoredMixedWord(primaryText, index: index, reread: checked.text,
                            corroboration: heard.text, isolatedCorroboration: isolated.text)
                        if let diagnostic {
                            contextDiagnostics.append(["kind": "isolated-mixed-word", "start": String(diagnostic.start),
                                "source": primaryText, "reread": checked.text, "independent": isolated.text,
                                "candidate": recovered ?? ""])
                        }
                        if let recovered { return RecognizedSpeech(text: primaryText, russianLexical: recovered, acoustic: heard) }
                    } else {
                        recordC1PreFilterSkip(.mixedWord)
                    }
                }
            }
            if BackchannelLanguage.confirmsOriginalMixedWordContext(original: primaryText, rendered: text,
                    index: index, corroboration: heard.text) {
                text = primaryText
                needsLexicalCheck = BackchannelLanguage.shouldRecheckLexical(text, duration: duration, vocabulary: vocabulary)
            }
        }
        let checkScript = BackchannelLanguage.shouldVerifyShortScript(text, duration: duration, vocabulary: vocabulary)
        if checkScript || needsLexicalCheck {
            let decoded = try await generate(language: nil, context: "", c1Reason: .earlyLexicalOrScript)
            if BackchannelLanguage.confirmsCyrillicSource(original: text, reread: decoded.text, language: decoded.language) {
                return RecognizedSpeech(text: text, acoustic: spellingEvidence)
            }
            let words = RussianRecognition.words(text)
            let shortLatinWord = words.count == 1 && words[0].count <= 3 && words[0].utf8.allSatisfy { (97...122).contains($0) }
            let latinTurn = BackchannelLanguage.isLatinSpeech(text)
            let forceShortDiscourseCheck = latinTurn
                && BackchannelLanguage.shouldForceRussianCheckOnShortDiscourseLatin(text, duration: duration, vocabulary: vocabulary)
            let paddedConfirmsSource = BackchannelLanguage.confirmsLatinSource(original: text, reread: decoded.text)
            func verifyShortDiscourse(evidence: RecognitionAcousticResult?, audio: [Float],
                                      retainedEvidence: RecognitionAcousticResult?) async throws -> RecognizedSpeech? {
                guard forceShortDiscourseCheck,
                      let evidence, ParakeetRecognitionPolicy.hasRussianTextEvidence(evidence.text) else { return nil }
                if !collectC1 || BackchannelLanguage.canCorroborateShortDiscourseRussian(heard: evidence.text) {
                    let forced = try await generate(language: "Russian", context: "", audioSamples: audio, c1Reason: .earlyLexicalOrScript)
                    let forcedText = spokenVocabulary.apply(to: forced.text)
                    if let agreed = BackchannelLanguage.corroboratedShortDiscourseRussian(original: text, russian: forcedText,
                            corroboration: evidence.text, vocabulary: vocabulary) {
                        if let diagnostic {
                            contextDiagnostics.append(["kind": "short-discourse-latin", "start": String(diagnostic.start),
                                "track": diagnostic.track, "source": text, "independent": evidence.text,
                                "forcedRussian": forced.text, "candidate": agreed])
                        }
                        return RecognizedSpeech(text: text, russianLexical: agreed, acoustic: retainedEvidence)
                    }
                } else {
                    recordC1PreFilterSkip(.russianRereadAlternative)
                }
                if BackchannelLanguage.isUncertainShortDiscourseLatin(text, decodedLanguage: decoded.language,
                        corroboration: evidence.text) {
                    if let diagnostic {
                        contextDiagnostics.append(["kind": "short-discourse-uncertain", "start": String(diagnostic.start),
                            "track": diagnostic.track, "source": text, "independent": evidence.text,
                            "language": decoded.language ?? ""])
                    }
                    return RecognizedSpeech(text: text, uncertainLanguage: true, independentLanguage: false, acoustic: retainedEvidence)
                }
                return nil
            }
            // Padding helps the initial decode, but on a short reply it can
            // contribute more sound than the speaker's actual words.
            func isolatedReading() async throws -> RecognizedSpeech? {
                guard duration <= (latinTurn ? 6 : 2),
                      let range = SpeechCoverage.unpaddedTurn(start: speechStart, duration: duration,
                          sampleCount: samples.count, minimumPadding: shortLatinWord ? 0 : 320) else { return nil }
                let sameAudio = range.count == samples.count
                let core = sameAudio ? samples : Array(samples[range])
                let existing = sameAudio ? acoustic ?? spellingEvidence : nil
                let isolated = existing ?? acousticRecognition(core, using: russian, session: model, caller: "isolated-reading")
                if sameAudio { acoustic = isolated }
                guard forceShortDiscourseCheck || BackchannelLanguage.needsIsolatedLanguageRead(
                    latin: latinTurn, paddedConfirmsSource: paddedConfirmsSource, isolatedAcoustic: isolated?.text) else { return nil }
                let reread = sameAudio ? decoded : try await generate(language: nil, context: "", audioSamples: core, c1Reason: .earlyLexicalOrScript)
                let reading = BackchannelLanguage.isolatedLatinReading(original: text, reread: reread.text,
                    language: reread.language, corroboration: isolated?.text, vocabulary: vocabulary)
                let retainedEvidence = isolated?.offsettingWords(by: Double(range.lowerBound) / 16000)
                if forceShortDiscourseCheck {
                    let checkEvidence = isolated ?? (sameAudio ? nil : acoustic ?? acousticRecognition(samples, using: russian, session: model, caller: "short-discourse"))
                    let checkRetained = retainedEvidence ?? checkEvidence
                    if let verified = try await verifyShortDiscourse(evidence: checkEvidence, audio: core,
                            retainedEvidence: checkRetained) {
                        return verified
                    }
                }
                if reading == .source {
                    return RecognizedSpeech(text: text, independentLanguage: true, acoustic: retainedEvidence)
                }
                if case let .foreign(confirmed) = reading {
                    return RecognizedSpeech(text: confirmed, independentLanguage: true, acoustic: retainedEvidence)
                }
                if let isolated, let start = BackchannelLanguage.foreignEndingStart(original: text, reread: reread.text,
                    padded: decoded.text, language: reread.language, acoustic: isolated, sampleCount: core.count, vocabulary: vocabulary) {
                    let tail = Array(core[start...])
                    let focused = primaryGenerate(tail, model: model, caller: "foreign-ending")
                    let confirmed = BackchannelLanguage.confirmsForeignEnding(reread.text, focused: focused) {
                        self.primaryGenerate(tail + [Float](repeating: 0, count: 2_000), model: model, caller: "foreign-ending-padded")
                    }
                    if confirmed {
                        return RecognizedSpeech(text: reread.text, independentLanguage: true, acoustic: retainedEvidence)
                    }
                }
                guard let evidence = isolated, ParakeetRecognitionPolicy.hasRussianTextEvidence(evidence.text) else { return nil }
                var candidate: String?
                if case let .russian(agreed) = reading {
                    candidate = agreed
                } else if !latinTurn, reread.language?.lowercased() == "russian" {
                    candidate = checkScript ? BackchannelLanguage.agreedRussianText(reread.text, corroboration: evidence.text)
                        : (BackchannelLanguage.lexicalAlternative(original: text, russian: reread.text,
                            corroboration: evidence.text, vocabulary: vocabulary)
                            ?? BackchannelLanguage.agreedShortRussianReply(reread.text, corroboration: evidence.text))
                } else if reading == .disputed, !checkScript,
                          let agreed = BackchannelLanguage.agreedShortRussianReply(reread.text, corroboration: evidence.text) {
                    candidate = agreed
                }
                if candidate == nil, checkScript, !sameAudio {
                    candidate = BackchannelLanguage.repeatedOnsetAlternative(original: text, padded: decoded.text,
                        language: decoded.language, isolated: reread.text, acoustic: evidence.text)
                }
                var primary: String?
                if candidate == nil, shortLatinWord, RussianRecognition.words(evidence.text).count == 1 {
                    // A single syllable can flip the language label. Ask the
                    // multilingual primary for the same isolated sound. Silence
                    // supplies a word boundary without introducing another voice.
                    func confirms(_ audio: [Float]) -> Bool {
                        primary = self.primaryGenerate(audio, model: model, caller: "short-latin-word")
                        return BackchannelLanguage.lexicalAlternative(original: text, russian: evidence.text,
                            corroboration: primary, vocabulary: vocabulary) != nil
                    }
                    let silence = [Float](repeating: 0, count: 2_880)
                    if (!sameAudio && confirms(core)) || confirms(silence + core + silence) { candidate = evidence.text }
                }
                if candidate == nil, reading == .disputed, duration <= 2, let expandedSamples {
                    let expandedEvidence = acousticRecognition(expandedSamples, using: russian, session: model, caller: "disputed-expanded")
                    let expandedReread = try await generate(language: nil, context: "", audioSamples: expandedSamples, c1Reason: .earlyLexicalOrScript)
                    let expandedDecision = BackchannelLanguage.isolatedLatinReading(
                        original: text, reread: expandedReread.text, language: expandedReread.language,
                        corroboration: expandedEvidence?.text, vocabulary: vocabulary
                    )
                    if expandedDecision == .source {
                        return RecognizedSpeech(text: text, independentLanguage: true, acoustic: retainedEvidence)
                    }
                    if case let .foreign(confirmed) = expandedDecision {
                        return RecognizedSpeech(text: confirmed, independentLanguage: true, acoustic: retainedEvidence)
                    }
                    if case let .russian(agreed) = expandedDecision {
                        candidate = agreed
                    } else if !checkScript,
                              expandedReread.language?.lowercased() == "russian",
                              let expandedHeard = expandedEvidence?.text,
                              let agreed = BackchannelLanguage.agreedShortRussianReply(expandedReread.text, corroboration: expandedHeard) {
                        candidate = agreed
                    }
                }
                if let diagnostic {
                    contextDiagnostics.append(["kind": "isolated-language", "start": String(diagnostic.start),
                        "track": diagnostic.track, "source": text, "independent": evidence.text,
                        "reread": reread.text, "language": reread.language ?? "", "primary": primary ?? "",
                        "candidate": candidate ?? ""])
                }
                if candidate == nil, paddedConfirmsSource, reading == .disputed || reading == .unconfirmed {
                    return RecognizedSpeech(text: text, uncertainLanguage: reading == .disputed,
                        independentLanguage: false, acoustic: retainedEvidence)
                }
                guard let candidate else { return nil }
                return RecognizedSpeech(text: text, russianLexical: candidate, acoustic: retainedEvidence)
            }
            // Protect a name or quotation confirmed on the speaker's own audio,
            // including when the surrounding audio led to a different answer.
            if latinTurn, let reading = try await isolatedReading() { return reading }
            if paddedConfirmsSource {
                if forceShortDiscourseCheck {
                    let independent = acoustic ?? spellingEvidence ?? acousticRecognition(samples, using: russian, session: model, caller: "confirmed-latin")
                    acoustic = independent
                    if let verified = try await verifyShortDiscourse(evidence: independent, audio: samples,
                            retainedEvidence: independent) {
                        return verified
                    }
                }
                if let diagnostic {
                    contextDiagnostics.append(["kind": "confirmed-latin", "start": String(diagnostic.start),
                        "track": diagnostic.track, "source": text, "reread": decoded.text])
                }
                return RecognizedSpeech(text: text, independentLanguage: true)
            }
            let independent = acoustic ?? spellingEvidence ?? acousticRecognition(samples, using: russian, session: model, caller: "short-language")
            acoustic = independent
            let decodedIsSilent = decoded.language?.lowercased() == "none"
                && decoded.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if checkScript {
                var alternative = BackchannelLanguage.mixedRussianAlternative(original: text, language: decoded.language,
                    reread: decoded.text, corroboration: independent?.text)
                var forced: String?
                if alternative == nil, decoded.language?.lowercased() != "russian", !decodedIsSilent,
                   let heard = independent?.text, ParakeetRecognitionPolicy.hasRussianTextEvidence(heard) {
                    if !collectC1 || BackchannelLanguage.canCorroborateScriptReread(heard: heard) {
                        let checked = try await generate(language: "Russian", context: "", c1Reason: .earlyLexicalOrScript)
                        forced = checked.text
                        alternative = BackchannelLanguage.corroboratedScriptReread(checked.text, corroboration: heard)
                    } else {
                        recordC1PreFilterSkip(.scriptReread)
                    }
                }
                if let diagnostic {
                    contextDiagnostics.append(["kind": "mixed-language", "start": String(diagnostic.start),
                        "track": diagnostic.track, "source": text, "reread": decoded.text, "language": decoded.language ?? "",
                        "russianReread": forced ?? "", "independent": independent?.text ?? "", "candidate": alternative ?? ""])
                }
                if !latinTurn, alternative == nil, let reading = try await isolatedReading() { return reading }
                return RecognizedSpeech(text: text, russianLexical: alternative,
                    uncertainLanguage: latinTurn && alternative == nil && independent != nil,
                    independentLanguage: false, acoustic: independent)
            }
            let normalizedDecoded = spokenVocabulary.apply(to: decoded.text)
            var alternative = decoded.language?.lowercased() == "russian"
                ? (BackchannelLanguage.lexicalAlternative(original: text,
                        russian: normalizedDecoded,
                        corroboration: independent?.text, vocabulary: vocabulary)
                    ?? BackchannelLanguage.corroboratedShortRussianTurn(original: text,
                        language: decoded.language, reread: normalizedDecoded,
                        corroboration: independent?.text, vocabulary: vocabulary)
                    ?? independent.flatMap {
                        BackchannelLanguage.russianRereadAlternative(original: text,
                            russian: normalizedDecoded, corroboration: $0.text, vocabulary: vocabulary)
                    })
                : nil
            var russianReread: String?
            if alternative == nil, decoded.language?.lowercased() != "russian", !decodedIsSilent,
               !BackchannelLanguage.isBriefCyrillicSource(text, vocabulary: vocabulary),
               let heard = independent?.text, ParakeetRecognitionPolicy.hasRussianTextEvidence(heard) {
                if !collectC1 || BackchannelLanguage.canProvideRussianRereadAlternative(heard: heard) {
                    let checked = try await generate(language: "Russian", context: "", c1Reason: .earlyLexicalOrScript)
                    russianReread = checked.text
                    alternative = BackchannelLanguage.russianRereadAlternative(original: text,
                        russian: spokenVocabulary.apply(to: checked.text), corroboration: heard, vocabulary: vocabulary)
                } else {
                    recordC1PreFilterSkip(.russianRereadAlternative)
                }
            }
            if let diagnostic {
                contextDiagnostics.append(["kind": "short-language", "start": String(diagnostic.start),
                    "track": diagnostic.track, "source": text, "reread": decoded.text,
                    "language": decoded.language ?? "", "independent": independent?.text ?? "",
                    "russianReread": russianReread ?? "", "candidate": alternative ?? ""])
            }
            if let alternative {
                return RecognizedSpeech(text: text, russianLexical: alternative, acoustic: independent)
            }
            if !latinTurn, let reading = try await isolatedReading() { return reading }
            if BackchannelLanguage.isBriefCyrillicSource(text, vocabulary: vocabulary) {
                return RecognizedSpeech(text: text, acoustic: independent)
            }
            // Keep a disputed Latin reading tentative until conversation
            // context is available. Use padded microphone audio when both
            // models abstain to give faint overlapping replies another chance.
            // A valid empty GigaAM result is evidence. If the optional model
            // is unavailable, a multilingual decoder explicitly hearing a
            // different language is still a reason to question a whole clause.
            let otherLanguage = decoded.language.map { $0.lowercased() != "english" } ?? false
            uncertainLanguage = independent != nil || (otherLanguage && RussianRecognition.words(text).count >= 2)
            if isMic, BackchannelLanguage.hasNoSpeechEvidence(language: decoded.language,
                text: decoded.text, corroboration: independent?.text) {
                let retry = expandedSamples ?? BackchannelLanguage.retryAudio(samples)
                let checked = try await generate(language: nil, context: "", audioSamples: retry, c1Reason: .earlyLexicalOrScript)
                let confirmation = acousticRecognition(retry, using: russian, session: model, caller: "short-language-retry")
                if BackchannelLanguage.confirmsLatinSource(original: text, reread: checked.text) {
                    return RecognizedSpeech(text: text, acoustic: confirmation)
                }
                if checked.language?.lowercased() == "russian",
                   let alternative = BackchannelLanguage.lexicalAlternative(original: text,
                       russian: spokenVocabulary.apply(to: checked.text), corroboration: confirmation?.text, vocabulary: vocabulary) {
                    return RecognizedSpeech(text: text, russianLexical: alternative, acoustic: confirmation)
                }
                if BackchannelLanguage.hasNoSpeechEvidence(language: checked.language,
                    text: checked.text, corroboration: confirmation?.text) {
                    if let diagnostic {
                        contextDiagnostics.append(["kind": "short-unconfirmed", "start": String(diagnostic.start),
                            "track": diagnostic.track, "source": text])
                    }
                    return RecognizedSpeech(text: text, uncertainLanguage: true, acoustic: independent)
                }
            }
        }
        if BackchannelLanguage.shouldRecheck(text, duration: duration) {
            acoustic = acoustic ?? acousticRecognition(samples, using: russian, session: model, caller: "short-recheck")
            var alternative: String?
            if BackchannelLanguage.canVerifyAlternative(original: text, corroboration: acoustic?.text) {
                let decoded = try await generate(language: "Russian", context: "", c1Reason: .earlyShortLatinRecheck)
                alternative = BackchannelLanguage.alternative(original: text, russian: spokenVocabulary.apply(to: decoded.text),
                    corroboration: acoustic?.text, vocabulary: vocabulary)
            }
            if alternative == nil, let russian {
                let retry = BackchannelLanguage.retryAudio(samples)
                let independent: String?
                if let cachedEntry = self.precomputedAcoustic[AudioFingerprint(retry)] {
                    independent = cachedEntry?.text
                } else if !allowVerifier && model.memoryPolicy.prefersSequentialBatchModels {
                    onVerifierNeeded()
                    throw DeferredVerifier()
                } else {
                    independent = acousticRecognition(retry, using: russian, session: model, caller: "short-recheck-retry")?.text
                }
                if let independent, BackchannelLanguage.canVerifyAlternative(original: text, corroboration: independent) {
                    let checked = try await generate(language: "Russian", context: "", audioSamples: retry, c1Reason: .earlyShortLatinRecheck)
                    alternative = BackchannelLanguage.alternative(original: text, russian: spokenVocabulary.apply(to: checked.text),
                        corroboration: independent, vocabulary: vocabulary)
                }
            }
            return RecognizedSpeech(text: text, russianBackchannel: alternative, uncertainLanguage: uncertainLanguage,
                independentLanguage: unverifiedLanguage, acoustic: acoustic)
        }
        // Diarization can leave a complete lexical reply shorter than two
        // seconds, or clip its last syllable during an overlapping next turn.
        // Verify such replies with independent audio evidence, never a sentence
        // copied into the prompt. Expanded sound is accepted only on agreement.
        let shortRussian = isRussian && (0.35..<2).contains(duration)
            && (2...6).contains(RussianRecognition.words(text).count)
        var allowLocalSlavicBareK = true
        if shortRussian || (isRussian && duration >= 2) {
            acoustic = acoustic ?? acousticRecognition(samples, using: russian, session: model, caller: "short-or-russian")
            if duration <= 30, let heard = acoustic?.text,
               let repair = RussianRecognition.embeddedLatinRepair(original: text, heard: heard, vocabulary: vocabulary) {
                // Cross-check the actual turn without neighboring voices or a
                // Russian prompt that might translate a genuine code switch.
                let core = SpeechCoverage.unpaddedTurn(start: speechStart, duration: duration, sampleCount: samples.count)
                let checked = try await generate(language: nil, context: "", audioSamples: core.map { Array(samples[$0]) }, c1Reason: .earlyEmbeddedLatin)
                let confirmed = repair.confirmedText(language: checked.language, reread: checked.text)
                if let diagnostic {
                    contextDiagnostics.append(["kind": "embedded-latin", "start": String(diagnostic.start),
                        "track": diagnostic.track, "source": text, "independent": heard, "reread": checked.text,
                        "language": checked.language ?? "", "candidate": confirmed ?? ""])
                }
                return RecognizedSpeech(text: confirmed ?? text, acoustic: acoustic)
            }
            if let heard = acoustic?.text,
               let repair = RussianRecognition.sharedAlphabetSpelling(original: primaryText, heard: heard, vocabulary: vocabulary) {
                performanceDiagnostics?["qwenSharedAlphabetChecks", default: 0] += 1
                let checked = try await generate(language: nil, context: "", c1Reason: .earlySharedAlphabet)
                let confirmed = repair.confirmedText(language: checked.language, reread: checked.text)
                if confirmed != nil { performanceDiagnostics?["qwenSharedAlphabetAccepted", default: 0] += 1 }
                if let diagnostic {
                    contextDiagnostics.append(["kind": "shared-alphabet-spelling", "start": String(diagnostic.start),
                        "track": diagnostic.track, "source": primaryText, "independent": heard, "reread": checked.text,
                        "language": checked.language ?? "", "candidate": confirmed ?? ""])
                }
                // A forced or prompted reread cannot resolve a disagreement
                // about the language of this same word; only when Qwen already
                // heard Russian unprompted may downstream consensus proceed.
                if let confirmed {
                    return RecognizedSpeech(text: spokenVocabulary.apply(to: confirmed), acoustic: acoustic)
                }
                if checked.language?.lowercased() != "russian" {
                    return RecognizedSpeech(text: text, acoustic: acoustic)
                }
                allowLocalSlavicBareK = false
            }
        }
        if shortRussian, let russian, let independent = acoustic?.text,
           RussianRecognition.words(independent) != RussianRecognition.words(text) {
            if BackchannelLanguage.agreedShortRussianReply(text, corroboration: independent) != nil {
                return RecognizedSpeech(text: text, acoustic: acoustic)
            }
            if let evidence = acoustic, let rereads = RecognitionTrailingFragment.rereadRanges(
                source: text, speechStart: speechStart, duration: duration, sampleCount: samples.count),
               let fragment = RecognitionTrailingFragment(source: text, acoustic: evidence, core: rereads.exact, sampleCount: samples.count),
               RussianRecognition.preservesVocabulary(candidate: fragment.prefix, original: text, vocabulary: vocabulary) {
                let exact = Array(samples[rereads.exact])
                let coreReading: RecognitionAcousticResult?
                if let cachedEntry = self.precomputedAcoustic[AudioFingerprint(exact)] {
                    coreReading = cachedEntry
                } else if !allowVerifier && model.memoryPolicy.prefersSequentialBatchModels {
                    onVerifierNeeded()
                    throw DeferredVerifier()
                } else {
                    coreReading = acousticRecognition(exact, using: russian, session: model, caller: "trailing-core")
                }
                // Change only the right edge to verify that the neighboring
                // word disappeared because its audio was actually removed.
                let leftReading: RecognitionAcousticResult?
                if rereads.exact == rereads.retainingLeadingAudio {
                    leftReading = coreReading
                } else {
                    let leftAudio = Array(samples[rereads.retainingLeadingAudio])
                    if let cachedEntry = self.precomputedAcoustic[AudioFingerprint(leftAudio)] {
                        leftReading = cachedEntry
                    } else if !allowVerifier && model.memoryPolicy.prefersSequentialBatchModels {
                        onVerifierNeeded()
                        throw DeferredVerifier()
                    } else {
                        leftReading = acousticRecognition(leftAudio, using: russian, session: model, caller: "trailing-left")
                    }
                }
                if fragment.matchesCore(coreReading?.text), fragment.matchesCore(leftReading?.text) {
                    let padded = try await generate(language: nil, context: "", c1Reason: .earlyShortRussian)
                    let reread = try await generate(language: nil, context: "", audioSamples: exact, c1Reason: .earlyShortRussian)
                    if let verified = fragment.confirmedText(padded: padded.text, paddedLanguage: padded.language,
                                                            exact: reread.text, exactLanguage: reread.language) {
                        if let diagnostic {
                            contextDiagnostics.append(["kind": "trailing-fragment", "start": String(diagnostic.start),
                                "track": diagnostic.track, "source": text, "padded": padded.text, "reread": reread.text,
                                "independent": independent, "core": coreReading?.text ?? "", "candidate": verified])
                        }
                        return RecognizedSpeech(text: verified, acoustic: acoustic)
                    }
                }
            }
            let hints = spokenVocabulary.relevantTerms(in: [text, independent])
            if !hints.isEmpty {
                let checked = try await generate(language: "Russian", context: hints, promptVocabulary: hints, c1Reason: .earlyShortRussian)
                let candidate = spokenVocabulary.apply(to: checked.text.trimmingCharacters(in: .whitespacesAndNewlines))
                if let revised = RecognitionConsensus.revisedText(original: text, candidate: candidate,
                    corroboration: independent, vocabulary: vocabulary, allowShortTurn: true) {
                    return RecognizedSpeech(text: revised)
                }
            }
            if let expandedSamples, let independent = acousticRecognition(expandedSamples, using: russian, session: model, caller: "short-russian-expanded")?.text {
                if !collectC1 || RecognitionConsensus.canReviseExpandedShortTurn(
                    original: text, corroboration: independent, vocabulary: vocabulary) {
                    let checked = try await generate(language: "Russian", context: "", audioSamples: expandedSamples, c1Reason: .earlyShortRussian)
                    let candidate = spokenVocabulary.apply(to: checked.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    if let revised = RecognitionConsensus.revisedText(original: text, candidate: candidate,
                        corroboration: independent, vocabulary: vocabulary, allowShortTurn: true, expandedAudio: true) {
                        return RecognizedSpeech(text: revised)
                    }
                } else {
                    recordC1PreFilterSkip(.expandedShortTurn)
                }
            }
        }
        if isRussian, duration >= 2, let rawResult = acoustic {
            let rawHypothesis = rawResult.text
            let canonical = spokenVocabulary.apply(to: rawHypothesis)
            let (hypothesis, cyrillicSites) = spokenVocabulary.promptAssessment(canonical: canonical)
            let usesCyrillicHints = !cyrillicSites.isEmpty
            // Resolve unambiguous grammar, spelling and vocalized hesitations
            // strictly from already-heard forms before invoking Qwen3-ASR.
            var localResolution = RecognitionConsensus.resolveLocalDisagreements(
                original: text, corroboration: canonical, vocabulary: vocabulary,
                allowSlavicBareK: allowLocalSlavicBareK)
            if localResolution.localEdits > 0 {
                text = localResolution.text
                performanceDiagnostics?["localGrammarEdits", default: 0] += Double(localResolution.localEdits)
            }
            if let collapsed = RecognitionConsensus.collapsingConfirmedPhraseLoop(
                original: text, acoustic: canonical, verified: nil, vocabulary: vocabulary)
                ?? (rawHypothesis != canonical ? RecognitionConsensus.collapsingConfirmedPhraseLoop(
                    original: text, acoustic: rawHypothesis, verified: nil, vocabulary: vocabulary) : nil) {
                text = collapsed
                localResolution = RecognitionConsensus.resolveLocalDisagreements(
                    original: text, corroboration: canonical, vocabulary: vocabulary,
                    allowSlavicBareK: allowLocalSlavicBareK)
                if localResolution.localEdits > 0 {
                    text = localResolution.text
                    performanceDiagnostics?["localGrammarEdits", default: 0] += Double(localResolution.localEdits)
                }
            }
            let agreedAfterNormalization = RecognitionConsensus.hasAgreedAfterNormalization(
                text: text,
                canonical: canonical,
                hypothesis: hypothesis,
                rawHypothesis: rawHypothesis,
                usesCyrillicHints: usesCyrillicHints,
                localResolution: localResolution,
                spokenVocabulary: spokenVocabulary
            )
            if agreedAfterNormalization && localResolution.fullyResolved
                && RussianRecognition.words(text) != RussianRecognition.words(canonical) {
                performanceDiagnostics?["qwenResolvedLocally", default: 0] += 1
            }
            let unlistedEdges = allowVerifier && agreedAfterNormalization && localResolution.localEdits == 0
                ? RecognitionConsensus.unlistedCrossScriptEdges(original: text, corroboration: rawHypothesis, vocabulary: vocabulary)
                : []
            let checkUnlistedEdge = !unlistedEdges.isEmpty
            let hasNumericNearMiss = !vocabulary.isEmpty
                && RussianRecognition.hasUnresolvedNumericAcronymNearMiss(in: text, vocabulary: vocabulary)
            let hasSuspiciousOOV = agreedAfterNormalization
                && !hasNumericNearMiss
                && RussianRecognition.hasSuspiciousGarbledRussianWord(in: text, vocabulary: vocabulary)
            let isPureSuspiciousOOV = hasSuspiciousOOV
                && !checkUnlistedEdge
                && RussianRecognition.words(text) == RussianRecognition.words(canonical)
            if checkUnlistedEdge || hasNumericNearMiss || hasSuspiciousOOV || (!agreedAfterNormalization
                && RussianRecognition.shouldRecheck(language: "Russian", duration: duration, original: text, alternative: hypothesis)) {
                try Task.checkCancellation()
                if checkUnlistedEdge || hasSuspiciousOOV || RussianRecognition.canRevise(original: text, corroboration: rawHypothesis,
                    hypothesis: hypothesis, vocabulary: vocabulary, dictionaryCorroboration: canonical) {
                    if !allowVerifier {
                        onVerifierNeeded()
                        throw DeferredVerifier()
                    }
                    // Use compact observed/near-miss glossary shortlist instead of huge 200+ term
                    // dictionaries so Qwen prefill stays fast while keeping small dictionaries and
                    // rare Cyrillic/Latin near-misses visible for acoustic confirmation.
                    let compactVocabulary = isPureSuspiciousOOV ? "" : spokenVocabulary.verificationVocabulary(in: [text, rawHypothesis])
                    func promptTerms(_ value: String) -> [String] {
                        value.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    }
                    var handledByCrop = false
                    var cropAttempted = false
                    let cropDuration = Double(samples.count) / 16_000
                    let projected = (isPureSuspiciousOOV || Self.enableFirstPassCrop)
                        && allowVerifier && cropDuration >= FirstPassCrop.minimumDuration
                        ? spokenVocabulary.projectedAcoustic(rawResult, canonicalText: canonical) : nil
                    if projected == nil && (isPureSuspiciousOOV || Self.enableFirstPassCrop) {
                        recordC1CropSkip(.duration2To5s)
                    }
                    if isPureSuspiciousOOV, let projected {
                        let suspicious = Set(RussianLexicon.suspiciousGarbledWords(in: text, vocabulary: vocabulary).map(\.word))
                        if !suspicious.isEmpty {
                            let tokenRanges = RecognitionTimedWords.tokenRanges(in: text)
                            let targetRanges = tokenRanges.filter { suspicious.contains(String(text[$0])) }
                            let focusWindows = RecognitionAudioFocus.windows(
                                original: text, targets: targetRanges, words: projected.words, duration: cropDuration)
                            if !focusWindows.isEmpty {
                                cropAttempted = true
                                let normalizedTokenRanges = tokenRanges.map { $0 }
                                var spliceEdits: [(Range<String.Index>, String)] = []
                                var allWindowsClean = true
                                var oovFailureReasons: [C1CropFallbackReason] = []
                                for window in focusWindows {
                                    let lo = max(0, min(samples.count, Int((window.audioRange.lowerBound * 16_000).rounded())))
                                    let hi = max(lo, min(samples.count, Int((window.audioRange.upperBound * 16_000).rounded())))
                                    guard hi > lo else {
                                        allWindowsClean = false
                                        oovFailureReasons.append(.oovAnchorFailed)
                                        continue
                                    }
                                    let cropClip = Array(samples[lo..<hi])
                                    let cropDur = Double(cropClip.count) / 16_000
                                    let cropMaxTokens = min(64, max(32, Int(cropDur * 12) + 8))
                                    performanceDiagnostics?["qwenFirstPassCropCalls", default: 0] += 1
                                    let cropChecked = try await generate(language: "Russian", context: "",
                                                                         audioSamples: cropClip, promptVocabulary: "",
                                                                         maxTokensOverride: cropMaxTokens,
                                                                         c1Reason: .firstPassOovCrop)
                                    guard (cropChecked.language?.lowercased() ?? "russian") == "russian" else {
                                        allWindowsClean = false
                                        oovFailureReasons.append(.nonRussianLanguage)
                                        continue
                                    }
                                    guard cropChecked.generationTokens < cropMaxTokens else {
                                        allWindowsClean = false
                                        oovFailureReasons.append(.maxTokensHit)
                                        continue
                                    }
                                    let cropText = cropChecked.text.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard let firstTok = normalizedTokenRanges.firstIndex(where: { $0.overlaps(window.target) }),
                                          let lastTok = normalizedTokenRanges.lastIndex(where: { $0.overlaps(window.target) }) else {
                                        allWindowsClean = false
                                        oovFailureReasons.append(.oovAnchorFailed)
                                        continue
                                    }
                                    let keyOf: (String) -> String = { $0.lowercased().replacingOccurrences(of: "ё", with: "е") }
                                    let origKeys = normalizedTokenRanges.map { keyOf(String(text[$0])) }
                                    let cropRanges = RecognitionTimedWords.tokenRanges(in: cropText)
                                    let cropKeys = cropRanges.map { keyOf(String(cropText[$0])) }
                                    func uniqueAnchor(_ anchor: [String], in keys: [String]) -> Int? {
                                        guard !anchor.isEmpty, keys.count >= anchor.count else { return nil }
                                        let hits = (0...(keys.count - anchor.count)).filter { keys[$0..<($0 + anchor.count)].elementsEqual(anchor) }
                                        return hits.count == 1 ? hits.first : nil
                                    }
                                    if firstTok < 2, lastTok + 3 < origKeys.count {
                                        let rightAnchor = Array(origKeys[(lastTok + 1)...(lastTok + 3)])
                                        if uniqueAnchor(rightAnchor, in: origKeys) != nil,
                                           let cropRight = uniqueAnchor(rightAnchor, in: cropKeys), cropRight > 0 {
                                            let gapRange = text.startIndex..<normalizedTokenRanges[lastTok + 1].lowerBound
                                            let cropReplacement = String(cropText[cropText.startIndex..<cropRanges[cropRight].lowerBound])
                                            spliceEdits.append((gapRange, cropReplacement))
                                            continue
                                        }
                                    } else if origKeys.count - lastTok - 1 < 2, firstTok >= 3 {
                                        let leftAnchor = Array(origKeys[(firstTok - 3)..<firstTok])
                                        if uniqueAnchor(leftAnchor, in: origKeys) != nil,
                                           let cropLeft = uniqueAnchor(leftAnchor, in: cropKeys), cropLeft + 3 < cropRanges.count {
                                            let gapRange = normalizedTokenRanges[firstTok - 1].upperBound..<normalizedTokenRanges[lastTok].upperBound
                                            let cropReplacement = String(cropText[cropRanges[cropLeft + 2].upperBound..<cropRanges.last!.upperBound])
                                            spliceEdits.append((gapRange, cropReplacement))
                                            continue
                                        }
                                    } else if firstTok >= 2, lastTok + 2 < origKeys.count {
                                        let leftAnchor = Array(origKeys[(firstTok - 2)..<firstTok])
                                        let rightAnchor = Array(origKeys[(lastTok + 1)...(lastTok + 2)])
                                        if uniqueAnchor(leftAnchor, in: origKeys) != nil,
                                           uniqueAnchor(rightAnchor, in: origKeys) != nil,
                                           let cropLeft = uniqueAnchor(leftAnchor, in: cropKeys),
                                           let cropRight = uniqueAnchor(rightAnchor, in: cropKeys),
                                           cropLeft + 2 <= cropRight {
                                            let gapRange = normalizedTokenRanges[firstTok - 1].upperBound..<normalizedTokenRanges[lastTok + 1].lowerBound
                                            let cropReplacement = String(cropText[cropRanges[cropLeft + 1].upperBound..<cropRanges[cropRight].lowerBound])
                                            spliceEdits.append((gapRange, cropReplacement))
                                            continue
                                        }
                                    }
                                    allWindowsClean = false
                                    oovFailureReasons.append(.oovAnchorFailed)
                                }
                                let ordered = spliceEdits.sorted { $0.0.lowerBound < $1.0.lowerBound }
                                var oovRevisedRejected = false
                                var oovConfirmedEdit = false
                                if !ordered.isEmpty,
                                   zip(ordered, ordered.dropFirst()).allSatisfy({ $0.0.upperBound <= $1.0.lowerBound }) {
                                    var splicedCandidate = text
                                    for (range, replacement) in ordered.reversed() {
                                        splicedCandidate.replaceSubrange(range, with: replacement)
                                    }
                                    if let revised = RecognitionConsensus.revisedText(
                                        original: text, candidate: splicedCandidate,
                                        corroboration: rawHypothesis, vocabulary: vocabulary,
                                        dictionaryCorroboration: canonical, isShortCrop: true) {
                                        text = revised
                                        oovConfirmedEdit = true
                                        if allWindowsClean {
                                            handledByCrop = true
                                            performanceDiagnostics?["qwenFirstPassCropAccepted", default: 0] += 1
                                        }
                                    } else if splicedCandidate == text && allWindowsClean {
                                        oovConfirmedEdit = true
                                        handledByCrop = true
                                        performanceDiagnostics?["qwenFirstPassCropAccepted", default: 0] += 1
                                    } else {
                                        oovRevisedRejected = true
                                    }
                                }
                                if handledByCrop {
                                    if collectC1 { c1Diagnostics.cropAcceptedJobs += 1 }
                                } else {
                                    performanceDiagnostics?["qwenFirstPassCropFallbacks", default: 0] += 1
                                    let fallbackReason = oovFailureReasons.first
                                        ?? (oovRevisedRejected ? .oovRevisedRejected : .oovAnchorFailed)
                                    recordC1CropFallback(fallbackReason, partialSuccess: oovConfirmedEdit && !spliceEdits.isEmpty)
                                }
                            } else if !rawResult.words.isEmpty && projected.words.isEmpty {
                                recordC1CropSkip(.projectedAcousticDroppedWords)
                            } else {
                                recordC1CropSkip(.oovNoWindows)
                            }
                        } else {
                            recordC1CropSkip(.oovNoWindows)
                        }
                    } else if Self.enableFirstPassCrop, let projected {
                        let primarySentenceBounds: [FirstPassCrop.PrimarySentenceRange] = (result.segments ?? []).compactMap { dict in
                            let startVal = (dict["start"] as? Double)
                                ?? (dict["start"] as? Float).map(Double.init)
                                ?? (dict["start"] as? NSNumber)?.doubleValue
                            let endVal = (dict["end"] as? Double)
                                ?? (dict["end"] as? Float).map(Double.init)
                                ?? (dict["end"] as? NSNumber)?.doubleValue
                            let segText = dict["text"] as? String ?? ""
                            guard let startVal, let endVal, startVal.isFinite, endVal.isFinite, endVal >= startVal else { return nil }
                            return FirstPassCrop.PrimarySentenceRange(start: startVal, end: endVal, text: segText)
                        }
                        let planResult = FirstPassCrop.planWithReason(
                            original: text, canonicalAcoustic: projected,
                            duration: cropDuration, rawAcoustic: rawResult, agreeingEdges: unlistedEdges,
                            primarySentenceBounds: primarySentenceBounds, spokenVocabulary: spokenVocabulary)
                        if let cropWindows = planResult.windows {
                            if FirstPassCrop.covers(cyrillicSites, in: canonical, words: projected.words, windows: cropWindows) {
                                cropAttempted = true
                                if checkUnlistedEdge {
                                    performanceDiagnostics?["qwenUnlistedEdgeCropAttempts", default: 0] += 1
                                }
                                var cropOutputs: [String] = []
                                cropOutputs.reserveCapacity(cropWindows.count)
                                var windowClean: [Bool] = []
                                windowClean.reserveCapacity(cropWindows.count)
                                var windowFailureReasons: [C1CropFallbackReason?] = []
                                windowFailureReasons.reserveCapacity(cropWindows.count)
                                var cropHasCyrillicHints = false
                                var cropPromptTermsByWindow: [[String]] = []
                                for window in cropWindows {
                                    let lo = max(0, min(samples.count, Int((window.audioRange.lowerBound * 16_000).rounded())))
                                    let hi = max(lo, min(samples.count, Int((window.audioRange.upperBound * 16_000).rounded())))
                                    guard hi > lo else {
                                        windowClean.append(false)
                                        windowFailureReasons.append(.spliceFailed)
                                        cropOutputs.append("")
                                        cropPromptTermsByWindow.append([])
                                        continue
                                    }
                                    let cropClip = Array(samples[lo..<hi])
                                    let cropDur = Double(cropClip.count) / 16_000
                                    let cropMaxTokens = min(64, max(32, Int(cropDur * 12) + 8))
                                    let cropVocab = spokenVocabulary.verificationVocabulary(in: [window.cropSourceText, window.cropHeardText])
                                    let (cropHyp, hasCyrillicHints) = spokenVocabulary.promptResult(window.cropHeardText)
                                    cropHasCyrillicHints = cropHasCyrillicHints || hasCyrillicHints
                                    let cropPrompt = RussianRecognition.context(vocabulary: cropVocab, hypothesis: cropHyp)
                                    performanceDiagnostics?["qwenFirstPassCropCalls", default: 0] += 1
                                    let cropChecked = try await generate(language: nil, context: cropPrompt,
                                                                         audioSamples: cropClip, promptVocabulary: cropVocab,
                                                                         maxTokensOverride: cropMaxTokens,
                                                                         c1Reason: .firstPassCrop)
                                    let windowFailReason: C1CropFallbackReason?
                                    if cropChecked.language?.lowercased() != "russian" {
                                        windowFailReason = .nonRussianLanguage
                                    } else if cropChecked.generationTokens >= cropMaxTokens {
                                        windowFailReason = .maxTokensHit
                                    } else if RecognitionPromptEcho.isEcho(cropChecked.text, context: cropPrompt, vocabulary: cropVocab) {
                                        windowFailReason = .promptEcho
                                    } else {
                                        windowFailReason = nil
                                    }
                                    guard windowFailReason == nil else {
                                        windowClean.append(false)
                                        windowFailureReasons.append(windowFailReason)
                                        cropOutputs.append("")
                                        cropPromptTermsByWindow.append([])
                                        continue
                                    }
                                    windowClean.append(true)
                                    windowFailureReasons.append(nil)
                                    cropOutputs.append(cropChecked.text)
                                    cropPromptTermsByWindow.append(spokenVocabulary.matchingPromptTerms(
                                        promptTerms(cropVocab), inAny: [cropHyp, window.cropSourceText]))
                                }
                                let originalText = text
                                var acceptedWindowIndices: Set<Int> = []
                                var sawRevisedRejected = false
                                if let spliced = FirstPassCrop.spliceIndependentlyWithEvidence(original: text, windows: cropWindows,
                                        cropOutputs: cropOutputs, normalizeOutput: spokenVocabulary.apply(to:)) {
                                    var cropPromptTerms: Set<String> = []
                                    for idx in spliced.acceptedIndices {
                                        cropPromptTerms.formUnion(cropPromptTermsByWindow[idx])
                                    }
                                    // The planner accounted for every disagreement. A term
                                    // in the full shortlist can also be accounted for by
                                    // agreement between both acoustic reads outside the crop.
                                    cropPromptTerms.formUnion(spokenVocabulary.matchingPromptTerms(
                                        promptTerms(compactVocabulary), inAll: [canonical, text]))
                                    if !cropPromptTerms.isEmpty { recordPromptedTerms(cropPromptTerms.sorted()) }
                                    if let revised = RussianRecognition.revisedText(original: text, candidate: spliced.normalized,
                                        corroboration: rawHypothesis, hypothesis: hypothesis, vocabulary: vocabulary,
                                        usesCyrillicHints: cropHasCyrillicHints, dictionaryCorroboration: canonical,
                                        rawCandidate: spliced.raw, isShortCrop: true) {
                                        text = revised
                                        acceptedWindowIndices = Set(spliced.acceptedIndices)
                                    } else if spliced.normalized == originalText {
                                        acceptedWindowIndices = Set(spliced.acceptedIndices)
                                    } else {
                                        sawRevisedRejected = true
                                    }
                                }
                                func isWindowHandled(_ idx: Int) -> Bool {
                                    windowClean[idx] && (
                                        acceptedWindowIndices.contains(idx)
                                        || FirstPassCrop.cropConfirmsSource(
                                            cropOutput: cropOutputs[idx],
                                            sourceText: cropWindows[idx].cropSourceText,
                                            normalizeOutput: spokenVocabulary.apply(to:)
                                        )
                                    )
                                }
                                let everyWindowHandled = cropWindows.indices.allSatisfy(isWindowHandled)
                                if everyWindowHandled {
                                    handledByCrop = true
                                    performanceDiagnostics?["qwenFirstPassCropAccepted", default: 0] += 1
                                    if collectC1 { c1Diagnostics.cropAcceptedJobs += 1 }
                                } else {
                                    handledByCrop = false
                                    performanceDiagnostics?["qwenFirstPassCropFallbacks", default: 0] += 1
                                    if collectC1 {
                                        let fallbackReason: C1CropFallbackReason = cropWindows.indices.compactMap { idx -> C1CropFallbackReason? in
                                            if let failReason = windowFailureReasons[idx] { return failReason }
                                            if !isWindowHandled(idx) {
                                                return sawRevisedRejected ? .revisedTextRejected : .spliceFailed
                                            }
                                            return nil
                                        }.first ?? (sawRevisedRejected ? .revisedTextRejected : .spliceFailed)
                                        let partialSuccess = cropWindows.indices.contains(where: isWindowHandled)
                                        recordC1CropFallback(fallbackReason, partialSuccess: partialSuccess)
                                    }
                                }
                            } else {
                                recordC1CropSkip(.cyrillicSitesNotCovered)
                            }
                        } else if !rawResult.words.isEmpty && projected.words.isEmpty {
                            recordC1CropSkip(.projectedAcousticDroppedWords)
                        } else if let skipReason = planResult.skipReason {
                            recordC1CropSkip(C1CropSkipReason(skipReason))
                        }
                    }
                    if !handledByCrop {
                        performanceDiagnostics?["qwenFirstPassFullAttempts", default: 0] += 1
                        if isPureSuspiciousOOV {
                            let checked = try await generate(language: "Russian", context: "", promptVocabulary: "",
                                                             c1Reason: .firstPassOovFull)
                            if (checked.language?.lowercased() ?? "russian") == "russian" {
                                let rawCandidate = checked.text.trimmingCharacters(in: .whitespacesAndNewlines)
                                if let revised = RecognitionConsensus.revisedText(
                                    original: text, candidate: rawCandidate,
                                    corroboration: rawHypothesis, vocabulary: vocabulary,
                                    dictionaryCorroboration: canonical)
                                    ?? RecognitionConsensus.collapsingConfirmedPhraseLoop(
                                        original: text, acoustic: rawHypothesis, verified: rawCandidate, vocabulary: vocabulary)
                                    ?? (canonical != rawHypothesis ? RecognitionConsensus.collapsingConfirmedPhraseLoop(
                                        original: text, acoustic: canonical, verified: rawCandidate, vocabulary: vocabulary) : nil) {
                                    text = revised
                                }
                            }
                        } else {
                            let promptContext = RussianRecognition.context(vocabulary: compactVocabulary, hypothesis: hypothesis, previousTail: priorSpeakerTail())
                            let checked = try await generate(language: nil, context: promptContext, promptVocabulary: compactVocabulary,
                                                             c1Reason: cropAttempted ? .firstPassFullAfterCropFallback : .firstPassFullDirect)
                            let candidate = spokenVocabulary.apply(to: checked.text.trimmingCharacters(in: .whitespacesAndNewlines))
                            if checked.language?.lowercased() == "russian" {
                                let terms = promptTerms(compactVocabulary)
                                if !terms.isEmpty { recordPromptedTerms(terms) }
                                if let revised = RussianRecognition.revisedText(original: text, candidate: candidate,
                                    corroboration: rawHypothesis, hypothesis: hypothesis, vocabulary: vocabulary,
                                    usesCyrillicHints: usesCyrillicHints, dictionaryCorroboration: canonical,
                                    rawCandidate: checked.text)
                                    ?? (canonical != rawHypothesis ? RecognitionConsensus.collapsingConfirmedPhraseLoop(
                                        original: text, acoustic: canonical, verified: candidate, vocabulary: vocabulary) : nil) {
                                    text = revised
                                }
                            }
                        }
                    }
                } else {
                    performanceDiagnostics?["qwenSkippedUnrepairable", default: 0] += 1
                }
                // Different acoustic boundaries can make the broad hypothesis
                // distract from a name. Retry only a still-missing explicit
                // name heard by the verifier; keep successful repairs intact.
                if let focusedName = spokenVocabulary.focusedNameHypothesis(original: text, corroboration: rawHypothesis) {
                    try Task.checkCancellation()
                    if !allowVerifier {
                        onVerifierNeeded()
                        throw DeferredVerifier()
                    }
                    let compactVocabulary = spokenVocabulary.verificationVocabulary(in: [text, rawHypothesis])
                    let focused = try await generate(language: nil, context: RussianRecognition.context(vocabulary: compactVocabulary, hypothesis: focusedName), promptVocabulary: compactVocabulary, c1Reason: .postFocusedName)
                    let candidate = spokenVocabulary.apply(to: focused.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    if focused.language?.lowercased() == "russian",
                       let revised = RussianRecognition.revisedText(original: text, candidate: candidate,
                            corroboration: rawHypothesis, hypothesis: focusedName, vocabulary: vocabulary, usesCyrillicHints: false,
                            dictionaryCorroboration: canonical, rawCandidate: focused.text),
                       spokenVocabulary.focusedNameHypothesis(original: revised, corroboration: rawHypothesis) == nil {
                        text = revised
                    }
                }
            }
        }
        if isRussian, duration >= 2, let acoustic,
           let reading = spokenVocabulary.cyrillicNameReading(original: text, acoustic: acoustic.text, primary: primaryText) {
            let checked = try await generate(language: nil, context: reading.context, promptVocabulary: reading.context, c1Reason: .postCyrillicName)
            if let revised = reading.confirmedText(checked.text, language: checked.language) {
                text = revised
            }
        }
        // An intact letter stem and a spoken ending can survive even when a
        // fused numeral is misspelled. Use that spelling only as an audio hint;
        // accept the same form only at matching, unique neighboring words.
        if isRussian,
           let numericContext = spokenVocabulary.numericRepairContext(in: text) {
            let checked = try await generate(language: "Russian", context: numericContext, promptVocabulary: numericContext, c1Reason: .postNumericRepair)
            if let revised = spokenVocabulary.restoringNumericName(original: text, candidate: checked.text) {
                text = revised
            }
        }
        // A base-only glossary can bias an otherwise correct numeric name
        // towards losing its spoken case ending. Re-decode only an observed
        // numeric name with alternative spellings, then keep just the locally
        // anchored ending. Unrelated speech never receives these extra hints.
        if isRussian,
           spokenVocabulary.needsNumericEndingCheck(in: text) {
            let numericVocabulary = spokenVocabulary.numericEndingVocabulary(in: text)
            let cropDuration = Double(samples.count) / 16_000
            let windows: [RecognitionAudioFocus.Window]
            if allowVerifier, cropDuration >= FirstPassCrop.minimumDuration, let rawResult = acoustic {
                let canonical = spokenVocabulary.apply(to: rawResult.text)
                let projected = spokenVocabulary.projectedAcoustic(rawResult, canonicalText: canonical)
                if !projected.words.isEmpty {
                    let targets = RussianRecognition.numericBaseRanges(in: text, vocabulary: vocabulary)
                    windows = RecognitionAudioFocus.windows(
                        original: text, targets: targets, words: projected.words, duration: cropDuration)
                } else {
                    windows = []
                }
            } else {
                windows = []
            }
            if !windows.isEmpty {
                for window in windows {
                    let lo = max(0, min(samples.count, Int((window.audioRange.lowerBound * 16_000).rounded())))
                    let hi = max(lo, min(samples.count, Int((window.audioRange.upperBound * 16_000).rounded())))
                    guard hi > lo else { continue }
                    let cropClip = Array(samples[lo..<hi])
                    let cropDur = Double(cropClip.count) / 16_000
                    let cropMaxTokens = min(64, max(32, Int(cropDur * 12) + 8))
                    let checked = try await generate(language: "Russian", context: numericVocabulary,
                        audioSamples: cropClip, promptVocabulary: numericVocabulary,
                        maxTokensOverride: cropMaxTokens, c1Reason: .postNumericEnding)
                    let candidate = spokenVocabulary.apply(to: checked.text.trimmingCharacters(in: .whitespacesAndNewlines))
                    if let revised = RussianRecognition.restoringNumericEndings(original: text, candidate: candidate, vocabulary: vocabulary) {
                        text = revised
                    }
                }
            } else {
                let checked = try await generate(language: "Russian", context: numericVocabulary,
                    promptVocabulary: numericVocabulary, c1Reason: .postNumericEnding)
                let candidate = spokenVocabulary.apply(to: checked.text.trimmingCharacters(in: .whitespacesAndNewlines))
                if let revised = RussianRecognition.restoringNumericEndings(original: text, candidate: candidate, vocabulary: vocabulary) {
                    text = revised
                }
            }
        }
        if isRussian, duration >= 2, let acoustic,
           let hint = spokenVocabulary.technologyRereadHint(in: text) {
            let corroboration = spokenVocabulary.apply(to: acoustic.text)
            if !collectC1 || RecognitionContext.canReviseTechnicalTerm(original: text, corroboration: corroboration, term: hint.term,
                sourceRange: hint.range, vocabulary: vocabulary) {
                let checked = try await generate(language: "Russian", context: hint.term, promptVocabulary: hint.term, c1Reason: .postTechnologyHint)
                let candidate = spokenVocabulary.apply(to: checked.text.trimmingCharacters(in: .whitespacesAndNewlines))
                if let revised = RecognitionContext.revisedTechnicalTerm(original: text, candidate: candidate,
                    corroboration: corroboration, term: hint.term, sourceRange: hint.range, vocabulary: vocabulary) {
                    text = revised
                }
            } else {
                recordC1PreFilterSkip(.technicalTerm)
            }
        }
        return RecognizedSpeech(text: text, uncertainLanguage: uncertainLanguage, independentLanguage: unverifiedLanguage, acoustic: acoustic)
        } catch is ParakeetRecognitionSession.VerifierUnavailable {
            return RecognizedSpeech(text: text, uncertainLanguage: uncertainLanguage, independentLanguage: unverifiedLanguage, acoustic: acoustic)
        } catch is DeferredVerifier {
            return RecognizedSpeech(text: text, uncertainLanguage: uncertainLanguage, independentLanguage: unverifiedLanguage, acoustic: acoustic)
        }
    }
}
