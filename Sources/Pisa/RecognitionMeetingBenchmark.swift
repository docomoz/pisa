import Darwin
import Foundation

/// Opt-in full-meeting replay. Source tracks are copied before inference;
/// neither the meeting library nor saved voice profiles are written.
enum RecognitionMeetingBenchmark {
    private static func currentPhysFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info.phys_footprint : 0
    }

    private final class MemoryTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var peak: UInt64 = 0
        func sample() -> UInt64 {
            let current = RecognitionMeetingBenchmark.currentPhysFootprintBytes()
            lock.lock()
            if current > peak { peak = current }
            let value = peak
            lock.unlock()
            return value
        }
        var peakBytes: UInt64 {
            lock.lock()
            defer { lock.unlock() }
            return peak
        }
    }
    private struct Request: Decodable {
        let meeting: Meeting
        let vocabulary: String
        let profiles: [VoiceProfile]
        var audioDirectory: String?
        var modelsDirectory: String?
    }

    static func run() async throws {
        let request = try JSONDecoder().decode(Request.self, from: FileHandle.standardInput.readDataToEndOfFile())
        let names = request.meeting.audioFiles.filter { !$0.contains(".clean.") }
        guard !names.isEmpty, Set(names).count == names.count,
              names.allSatisfy({ !$0.isEmpty && $0 == URL(fileURLWithPath: $0).lastPathComponent && !$0.contains("..") }),
              request.meeting.duration.isFinite, request.meeting.duration > 0,
              names.allSatisfy({ (request.meeting.audioOffsets[$0] ?? 0).isFinite }) else {
            throw PisaError.message("Invalid full-meeting benchmark request")
        }
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pisa")
        let model: URL
        let verifier: URL
        let speakers: URL
        if let directory = request.modelsDirectory {
            guard NSString(string: directory).isAbsolutePath else {
                throw PisaError.message("Benchmark modelsDirectory must be an absolute path")
            }
            let models = URL(fileURLWithPath: directory, isDirectory: true)
            model = models.appendingPathComponent(SpeechModelFiles.primaryDirectoryName)
            verifier = models.appendingPathComponent(SpeechModelFiles.verifierDirectoryName)
            speakers = models.appendingPathComponent("Speakers")
        } else {
            let preferences = try JSONDecoder().decode(Preferences.self,
                from: Data(contentsOf: root.appendingPathComponent("preferences.json")))
            let locations = try RecognitionModelLocations(preferences: preferences, models: root.appendingPathComponent("Models"))
            model = locations.primary
            verifier = locations.verifier
            speakers = root.appendingPathComponent("Models/Speakers")
        }
        let granted = model.startAccessingSecurityScopedResource()
        defer { if granted { model.stopAccessingSecurityScopedResource() } }
        let source = request.audioDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? root.appendingPathComponent("Audio", isDirectory: true)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pisa-meeting-benchmark-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let files = try names.map { name -> (URL, Double) in
            let copy = scratch.appendingPathComponent(name)
            try FileManager.default.copyItem(at: source.appendingPathComponent(name), to: copy)
            return (copy, request.meeting.audioOffsets[name] ?? 0)
        }
        let audioHashes = try Dictionary(uniqueKeysWithValues: files.map { file, _ in
            (file.lastPathComponent, try FileChecksum.sha256(at: file))
        })
        // Match AppState.setTurboEnabled: executor priority alone does not
        // prevent macOS from reducing a background app's activity.
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated,
            reason: "Turbo transcription benchmark")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let performance = TranscriptionPerformance(mode: .turbo)
        let transcriber = Transcriber()
        await transcriber.resetRecognitionPerformanceDiagnostics()
        SpeakerEmbeddingExtractor.resetInferenceMetrics()
        let began = DispatchTime.now().uptimeNanoseconds
        let memoryTracker = MemoryTracker()
        _ = memoryTracker.sample()
        let memorySampler = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                _ = memoryTracker.sample()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        defer { memorySampler.cancel() }
        let segments = try await Task(executorPreference: performance, priority: .userInitiated) {
            try await transcriber.transcribe(files: files, modelDirectory: model,
                context: request.vocabulary, speakerDirectory: speakers, verifierDirectory: verifier,
                profiles: request.profiles, performance: performance, collectDiagnostics: true) { fraction, phase in
                    let peak = memoryTracker.sample()
                    let event: [String: Any] = ["kind": "progress", "fraction": fraction, "phase": phase,
                        "elapsedSeconds": elapsed(since: began), "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
                        "physFootprintBytes": currentPhysFootprintBytes(), "peakMemoryBytes": peak]
                    if let data = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) {
                        FileHandle.standardOutput.write(data + Data([10]))
                    }
                }
        }.value
        memorySampler.cancel()
        let peakMemoryBytes = memoryTracker.sample()
        let seconds = elapsed(since: began)
        let embeddingMetrics = SpeakerEmbeddingExtractor.inferenceMetrics
        let encodedSegments = try JSONSerialization.jsonObject(with: JSONEncoder().encode(segments))
        let result: [String: Any] = [
            "kind": "result", "mode": "batch-turbo", "turboActivityHeld": true,
            "primaryRecognizer": "parakeet-tdt-v3", "primaryPrecision": "bfloat16",
            "meetingID": request.meeting.id.uuidString,
            "audioSHA256": audioHashes,
            "audioSeconds": request.meeting.duration, "seconds": seconds,
            "peakMemoryBytes": peakMemoryBytes,
            "segments": encodedSegments,
            "contextDiagnostics": await transcriber.recognitionContextDiagnostics(),
            "recognitionPerformance": await transcriber.recognitionPerformanceDiagnostics(),
            "speakerEmbeddingPerformance": ["calls": embeddingMetrics.attemptedCalls,
                "successfulCalls": embeddingMetrics.successfulCalls, "seconds": embeddingMetrics.inferenceSeconds],
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "physicalMemory": ProcessInfo.processInfo.physicalMemory,
            "processorCount": ProcessInfo.processInfo.activeProcessorCount,
            "thermalState": ProcessInfo.processInfo.thermalState.rawValue,
            "operatingSystem": ProcessInfo.processInfo.operatingSystemVersionString
        ]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .withoutEscapingSlashes])
        FileHandle.standardOutput.write(data + Data([10]))
        print("RECOGNITION_MEETING_BENCHMARK_OK")
    }

    private static func elapsed(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
    }
}
