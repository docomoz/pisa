import Foundation
import AVFoundation
import Combine

/// Local, synthetic component integration fixture. This does not instantiate
/// AppState or capture real devices and must never touch a user's recording.
public enum LivePipelineTests {
    @MainActor public static func run() async throws {
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw PisaError.message(message) }
        }
        let payload = try JSONDecoder().decode([String: [Float]].self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard let far = payload["far"], let near = payload["near"], let short = payload["short"],
              !far.isEmpty, !near.isEmpty, !short.isEmpty else { throw PisaError.message("Missing synthetic far/near/short voices") }
        let rate = 16000
        // Allow the actual synthesized clips to cross the nominal 15 s/25 s
        // boundaries naturally; truncating them would invalidate the test.
        try check(far.count <= rate * 16 && near.count <= rate * 8 && short.count <= rate * 3, "Synthetic voices exceed fixture intervals")
        let userRoot = TestSupportPaths.applicationSupportPisa()
        let preferencesURL = userRoot.appendingPathComponent("preferences.json")
        let preferences = FileManager.default.fileExists(atPath: preferencesURL.path)
            ? try JSONDecoder().decode(Preferences.self, from: Data(contentsOf: preferencesURL)) : Preferences()
        let locations = try RecognitionModelLocations(preferences: preferences, models: userRoot.appendingPathComponent("Models"))
        let model = locations.primary, verifier = locations.verifier
        let access = model.startAccessingSecurityScopedResource()
        defer { if access { model.stopAccessingSecurityScopedResource() } }
        let speakerDirectory = userRoot.appendingPathComponent("Models/Speakers")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pisa-live-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try MeetingLibrary(root: root)
        var meeting = Meeting(title: "Synthetic live fixture", source: "Системный звук")
        let remote = library.audioDirectory.appendingPathComponent("fixture-remote.caf")
        let mic = library.audioDirectory.appendingPathComponent("fixture-mic.caf")
        meeting.audioFiles = [remote.lastPathComponent, mic.lastPathComponent]
        let micOffset = 0.000017 // The capture clocks need not share a sample boundary.
        meeting.audioOffsets = [remote.lastPathComponent: 0, mic.lastPathComponent: micOffset]
        meeting.status = .processing; meeting.liveCommittedUntil = 0
        try library.save(meeting)
        let total = 48 * rate
        var remoteSamples = [Float](repeating: 0, count: total)
        for start in [0, 30 * rate] {
            for i in far.indices { remoteSamples[start + i] += far[i] }
        }
        var micSamples = [Float](repeating: 0, count: total)
        for i in 0..<total {
            if i >= 640 { micSamples[i] += remoteSamples[i - 640] * 0.4 }
            if i >= 860 { micSamples[i] += remoteSamples[i - 860] * 0.12 }
        }
        for i in near.indices { micSamples[18 * rate + i] += near[i] }
        for i in short.indices { micSamples[41 * rate + i] += short[i] }
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
        let remoteWriter = try AVAudioFile(forWriting: remote, settings: format.settings)
        let micWriter = try AVAudioFile(forWriting: mic, settings: format.settings)
        var writersClosed = false
        defer { if !writersClosed { remoteWriter.close(); micWriter.close() } }
        func append(_ writer: AVAudioFile, samples: [Float], from: Int, to: Int) throws {
            let count = to - from
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { throw PisaError.message("Fixture buffer unavailable") }
            buffer.frameLength = AVAudioFrameCount(count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + from, count: count) }
            try writer.write(from: buffer)
        }
        var written = 0
        func grow(to seconds: Int) throws {
            let end = seconds * rate
            try append(remoteWriter, samples: remoteSamples, from: written, to: end)
            try append(micWriter, samples: micSamples, from: written, to: end)
            written = end
        }
        func boundaries() -> [CaptureTrackBoundary] {
            [CaptureTrackBoundary(url: remote, offset: 0, frames: Int64(written), sampleRate: Double(rate)),
             CaptureTrackBoundary(url: mic, offset: micOffset, frames: Int64(written), sampleRate: Double(rate))]
        }
        let transcriber = Transcriber()
        var scheduler = LiveTranscriptionSchedule()
        var initialModel: ObjectIdentifier?
        var initialRussianModel: ObjectIdentifier?
        var recognized: [(Double, Double)] = []
        func process(_ window: LiveTranscriptionSchedule.Window, available: Double, stopped: Bool) async throws {
            let temp = root.appendingPathComponent("window-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: temp) }
            func recognize(until end: Double) async throws -> [TranscriptSegment] {
                let input = try CaptureWindow.live(boundaries(), start: window.start, end: end, directory: temp)
                try check(!input.files.isEmpty, "No fixture tracks in window")
                let pass = try await transcriber.transcribeWindow(files: input.files.map { ($0.url, $0.offset) },
                    echoHistory: input.echoHistory, modelDirectory: model, context: "", speakerDirectory: speakerDirectory,
                    verifierDirectory: verifier, performance: TranscriptionPerformance(), preceding: [], boundaryCheck: nil,
                    commitWindow: window)
                try check(pass.segments.allSatisfy { $0.start >= window.start }, "Committed audio was transcribed twice")
                return pass.segments
            }
            var result = try await recognize(until: min(available, window.end + 2))
            guard let identity = await transcriber.liveModelIdentity() else { throw PisaError.message("Live model not retained") }
            if let initialModel { try check(identity == initialModel, "Model was not reused across windows") }
            else { initialModel = identity }
            guard let russianIdentity = await transcriber.liveRussianModelIdentity() else { throw PisaError.message("Russian verifier not retained") }
            if let initialRussianModel { try check(russianIdentity == initialRussianModel, "Russian verifier was not reused across windows") }
            else { initialRussianModel = russianIdentity }
            var commitEnd = LiveTranscriptionSchedule.safeBoundary(start: window.start, proposed: window.end, segments: result)
            if commitEnd == window.start {
                if !stopped { _ = scheduler.deferBoundary(window); return }
                // Same conservative fallback as AppState after stop.
                result = try await recognize(until: window.end)
                commitEnd = window.end
            } else { result.removeAll { $0.end > commitEnd } }
            result = try result.map { original in
                var segment = original
                guard let name = segment.audioFile else { throw PisaError.message("Missing playback reference") }
                let originalFile = name.contains("-mic.") ? mic : remote
                try check(FileManager.default.fileExists(atPath: originalFile.path), "Original audio unavailable")
                segment.audioFile = originalFile.lastPathComponent
                return segment
            }
            let pendingLanguageEvidence = await transcriber.commitLiveWindow(through: commitEnd)
            var latest = try library.read(meeting.id)
            latest.segments.append(contentsOf: result); latest.segments.sort { $0.start < $1.start }
            if let pendingLanguageEvidence {
                latest.segments = BackchannelLanguage.reconcileLiveWindow(
                    latest.segments, evidence: pendingLanguageEvidence, vocabulary: "")
            }
            latest.liveCommittedUntil = commitEnd
            try library.save(latest)
            scheduler.commit(window, through: commitEnd)
            recognized.append((window.start, commitEnd))
        }
        do {
            try grow(to: 17)
            guard let first = scheduler.next(available: 15, stopped: false) else { throw PisaError.message("First live batch not scheduled") }
            try await process(first, available: 17, stopped: false)
            try grow(to: 32)
            guard let second = scheduler.next(available: 30, stopped: false) else { throw PisaError.message("Second live batch not scheduled") }
            try await process(second, available: 32, stopped: false)
            let draft = try library.read(meeting.id)
            let draftText = draft.segments.filter { $0.speaker == "Я" }.map(\.text).joined(separator: " ").lowercased()
            print("LIVE_FIXTURE_DRAFT", draftText)
            try check(draftText.split(whereSeparator: { !$0.isLetter }).contains("четверг"), "Near phrase not present in draft before stop")
            let beforePause = scheduler.committed
            try grow(to: 48)
            try check(scheduler.next(available: 46, stopped: false, paused: true) == nil && scheduler.committed == beforePause, "Paused processing advanced cursor")
            let persisted = try library.read(meeting.id)
            try check(persisted.liveCommittedUntil == beforePause && persisted.segments == draft.segments, "Draft cursor or segments failed to persist")
            scheduler = LiveTranscriptionSchedule(committed: beforePause)
            remoteWriter.close(); micWriter.close(); writersClosed = true
            while let tail = scheduler.next(available: 48, stopped: true) {
                try check(tail.start >= beforePause, "Committed prefix scheduled again after stop")
                try await process(tail, available: 48, stopped: true)
            }
            let final = try library.read(meeting.id)
            let localText = final.segments.filter { $0.speaker == "Я" }.map(\.text).joined(separator: " ").lowercased()
            let matches = localText.split(whereSeparator: { !$0.isLetter }).filter { $0 == "четверг" }.count
            try check(matches == 1, "Near keyword was lost or duplicated: \(matches)")
            let shortText = final.segments.filter { $0.speaker == "Я" && $0.start < 44.5 && $0.end > 40.9 }.map(\.text).joined(separator: " ").lowercased()
            let shortMatches = shortText.split(whereSeparator: { !$0.isLetter }).filter { $0 == "да" }.count
            try check(shortMatches == 1, "Short tail answer was lost or duplicated: \(shortMatches), text=\(shortText)")
            try check(final.segments.allSatisfy { $0.audioFile.map { meeting.audioFiles.contains($0) } ?? false }, "Dangling temporary playback reference")
            try check(!recognized.isEmpty && recognized.last?.1 == 48, "Uncommitted tail was not drained")
            let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
            try check(!remaining.contains(where: { $0.hasPrefix("window-") }), "Temporary window leaked")

            // Exercise cancellation while the cached model's short-stream
            // collector is actually active, then join before model cleanup.
            let cancelMic = root.appendingPathComponent("cancel-mic.caf")
            var cancelAudio = [Float](repeating: 0, count: rate / 4)
            cancelAudio.append(contentsOf: short.map { $0 * 0.1 })
            cancelAudio.append(contentsOf: repeatElement(0, count: rate / 3))
            let cancelWriter = try AVAudioFile(forWriting: cancelMic, settings: format.settings)
            try append(cancelWriter, samples: cancelAudio, from: 0, to: cancelAudio.count)
            cancelWriter.close()
            let cancelTask = Task(priority: .utility) {
                try await transcriber.transcribe(files: [(cancelMic, 0)], modelDirectory: model, context: "", speakerDirectory: speakerDirectory, verifierDirectory: verifier, profiles: [], quiet: true, live: true) { _, _ in }
            }
            do {
                let deadline = Date().addingTimeInterval(30)
                var observedActive = false
                while Date() < deadline {
                    try Task.checkCancellation()
                    if await transcriber.shortDecodeIsActive() { observedActive = true; break }
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                try check(observedActive, "Short decode did not become active before timeout")
                cancelTask.cancel()
                let outcome = await cancelTask.result
                guard case .failure(let failure) = outcome, failure is CancellationError else {
                    throw PisaError.message("Active short decode did not finish with CancellationError")
                }
                let activeAfterJoin = await transcriber.shortDecodeIsActive()
                try check(!activeAfterJoin, "Short decode collector remained active after cancellation")
                print("LIVE_SHORT_CANCELLATION_OK collector_joined=true")
            } catch {
                cancelTask.cancel()
                _ = await cancelTask.result
                throw error
            }
            print("LIVE_PIPELINE_TEST_OK cursor=\(scheduler.committed) windows=\(recognized.count) near_keyword_count=\(matches) short_count=\(shortMatches)")
        } catch {
            await transcriber.finishLive()
            throw error
        }
        await transcriber.finishLive()
        let releasedModel = await transcriber.liveModelIdentity()
        try check(releasedModel == nil, "Live model was not released")
        let releasedRussianModel = await transcriber.liveRussianModelIdentity()
        try check(releasedRussianModel == nil, "Russian verifier was not released")
    }
    /// Run stop, crash, and finish in separate processes against the same synthetic recording.
    @MainActor static func runBatchResume(mode: String, root: URL) async throws {
        let library = try MeetingLibrary(root: root)
        let audio = try library.audioURL("batch-resume-fixture.wav")
        let file = try AVAudioFile(forReading: audio)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        guard (60..<120).contains(duration) else { throw PisaError.message("Expected two recognition ranges") }
        var meeting: Meeting
        if let existing = try library.all().first { meeting = existing }
        else {
            meeting = Meeting(title: "Синтетическая проверка продолжения", source: "Аудиофайл")
            meeting.titleOrigin = .custom
            meeting.audioFiles = [audio.lastPathComponent]
            meeting.duration = duration
            try library.save(meeting)
        }
        let checkpointURL = library.batchTranscriptionURL(meeting.id)
        let checkpoint = try BatchTranscriptionCheckpoint.load(from: checkpointURL)
        let previousIDs = Set(checkpoint?.recognition.segments.map(\.id) ?? [])
        let state = AppState(rootURL: root)
        state.modelSetup.phase = .ready
        if mode != "stop" {
            guard let checkpoint, !previousIDs.isEmpty,
                  state.meetings.first?.interruptedBatchProgress == checkpoint.progress else {
                throw PisaError.message("Interrupted progress was not restored from disk")
            }
        }
        let expectedStart = min(checkpoint?.progress ?? 0, 0.99)
        var initialFraction: Double?
        let progress = state.$progress.dropFirst().sink { fraction in
            if fraction > 0, initialFraction == nil { initialFraction = fraction }
            if mode == "stop", fraction > 0.45 { state.cancelProcessing(for: meeting.id) }
            if mode == "crash", fraction >= 0.90 { _exit(77) }
        }
        defer { progress.cancel() }
        let timeoutValue = ProcessInfo.processInfo.environment["PISA_BATCH_RESUME_TIMEOUT_SECONDS"] ?? "120"
        guard let timeout = Double(timeoutValue), timeout.isFinite, (1...1800).contains(timeout) else {
            throw PisaError.message("PISA_BATCH_RESUME_TIMEOUT_SECONDS must be between 1 and 1800")
        }
        state.enqueue(meeting.id)
        let deadline = ContinuousClock.now + .seconds(timeout)
        do {
            while state.processingID != nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
            }
            guard state.processingID == nil else {
                throw PisaError.message("Batch resume timed out after \(timeout) seconds at \(state.progress): \(state.phase)")
            }
        } catch {
            // The launcher exits after this method throws. Do not destroy MLX's
            // process-wide state while a synchronous load/decode is still active.
            // This independent task also drains when the test task was cancelled.
            let drain = Task { @MainActor in
                state.cancelProcessing(for: meeting.id)
                while state.processingID != nil {
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }
            // AppState clears processingID only in the worker's terminal defer,
            // after transcribe has returned and its local models have unwound.
            await drain.value
            throw error
        }
        let latest = try library.read(meeting.id)
        guard state.processingID == nil, let initialFraction, initialFraction >= expectedStart else {
            throw PisaError.message("Recognition did not continue at the saved fraction")
        }
        if mode == "stop" {
            guard latest.status == .failed, let saved = try BatchTranscriptionCheckpoint.load(from: checkpointURL),
                  !saved.recognition.segments.isEmpty, latest.interruptedBatchProgress == saved.progress else {
                throw PisaError.message("Stopping discarded the recognized range")
            }
            print("BATCH_RESUME_STOP_OK", saved.progress)
        } else {
            guard mode == "finish", checkpoint?.firstPassComplete == true,
                  latest.status == .ready, previousIDs == Set(latest.segments.map(\.id)),
                  latest.segments.contains(where: { $0.start < 60 }), latest.segments.contains(where: { $0.start >= 60 }),
                  Set(latest.segments.map(\.id)).count == latest.segments.count,
                  try BatchTranscriptionCheckpoint.load(from: checkpointURL) == nil else {
                throw PisaError.message("Resume repeated, lost, or failed to finalize saved audio")
            }
            print("BATCH_RESUME_FINISH_OK", initialFraction, latest.segments.count)
        }
    }

    @MainActor static func testThermalFairFinalization() async throws {
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            if !condition() { throw PisaError.message(message) }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Thermal-Fair-Resume-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }

        let state = AppState(
            rootURL: root,
            memoryPolicy: SystemMemoryPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        )
        state.thermalStateProvider = { .fair }
        state.titleGeneratorOverride = { _, _ in nil }

        let model = state.library.root.appendingPathComponent("Models/" + SpeechModelFiles.primaryDirectoryName)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: model.appendingPathComponent("config.json"))
        state.modelSetup.phase = .ready

        let audioName = "thermal-fair-mic.caf"
        let rate = 16_000
        let durationSeconds = 3
        let frames = rate * durationSeconds
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else {
            throw PisaError.message("Unable to allocate synthetic audio buffer")
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        for frame in 0..<frames {
            samples[frame] = Float(sin(Double(frame) * 0.05) * 0.1)
        }
        do {
            let file = try AVAudioFile(forWriting: state.library.audioURL(audioName), settings: format.settings)
            try file.write(from: buffer)
            file.close()
        }

        var meeting = Meeting(title: "Запись при умеренном нагреве", source: state.source)
        meeting.titleOrigin = .custom
        meeting.status = .processing
        meeting.audioFiles = [audioName]
        meeting.duration = Double(durationSeconds)
        meeting.liveCommittedUntil = Double(durationSeconds)
        var segment = TranscriptSegment(start: 0, end: 2.5, speaker: "Я", text: "Сохранённая реплика черновика")
        segment.audioFile = audioName
        meeting.segments = [segment]
        state.update(meeting)

        var observedStatuses: [String] = []
        let observation = state.$liveStatus.sink { observedStatuses.append($0) }
        defer { observation.cancel() }

        state.enqueue(meeting.id)
        let deadline = ContinuousClock.now + .seconds(5)
        while state.processingID != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        try check(state.processingID == nil, "Thermal .fair finalization did not finish (liveStatus: \(state.liveStatus))")
        try check(!observedStatuses.contains("Обработка отложена до охлаждения"), "Thermal .fair finalization deferred for cooling")
        let finalized = try state.library.read(meeting.id)
        try check(finalized.status == .ready, "Expected .ready status, got \(finalized.status)")
        try check(finalized.liveCommittedUntil == nil, "Expected liveCommittedUntil to be cleared")
        try check(finalized.segments == meeting.segments, "Committed segments changed during finalization")
        try check(state.message == nil, "Unexpected error message: \(state.message ?? "")")
    }

}
