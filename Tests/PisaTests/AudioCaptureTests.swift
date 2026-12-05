import AVFoundation
import Foundation
import os

/// Opt-in hardware check. Uses a temporary directory, never the meeting library.
enum AudioCaptureTests {
    private struct ProbeState {
        var onFailureCalls: [String] = []
        var stopSystemAudioCount = 0
        var stopMicrophoneCount = 0
        var hopCapturedFailure = false
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw PisaError.message(message) }
    }

    @MainActor static func runStartupRaceRegression() async throws {
        try await testAudioCaptureStartupWriteFailure()
        try await testAppStateStartupHopFailure()
        try await testAppStatePostStartFailureStopsRecording()
        try await testAudioCaptureFlushesNormalizerOnStopAndMicrophoneSwitch()
    }

    @MainActor
    private static func testAudioCaptureStartupWriteFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Capture-Startup-Race-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let capture = AudioCapture()
        defer { capture.startupTestHooks = nil }
        let probe = OSAllocatedUnfairLock(initialState: ProbeState())
        capture.onFailure = { message in
            probe.withLock { $0.onFailureCalls.append(message) }
        }
        capture.startupTestHooks = AudioCapture.StartupTestHooks(
            prepare: {},
            startSystemAudio: {
                capture.enqueueSampleForTest(systemAudio: true, timestamp: 1.0)
            },
            startMicrophone: {
                // Non-finite timestamp hits write(_:type:timestamp:) -> recordWriteFailure on capture.queue during startup.
                capture.enqueueSampleForTest(systemAudio: false, timestamp: .nan)
            },
            stopSystemAudio: {
                probe.withLock { $0.stopSystemAudioCount += 1 }
            },
            stopMicrophone: {
                probe.withLock { $0.stopMicrophoneCount += 1 }
            }
        )

        var threwStartupError = false
        do {
            try await capture.start(folder: root, id: UUID())
        } catch {
            threwStartupError = true
        }
        try check(threwStartupError, "AudioCapture.start did not throw when writeError occurred during startup")
        let afterFailure = probe.withLock { $0 }
        try check(afterFailure.onFailureCalls.isEmpty, "AudioCapture.onFailure fired while startup was still in progress")
        try check(afterFailure.stopSystemAudioCount == 1 && afterFailure.stopMicrophoneCount == 1,
                  "AudioCapture.start did not tear down both tracks after startup writeError")
        let leftover = try FileManager.default.contentsOfDirectory(atPath: root.path)
        try check(leftover.isEmpty, "Failed startup left partial audio files behind: \(leftover)")

        // A subsequent capture session must start cleanly and not inherit stale writeError/isStartingCapture state.
        capture.startupTestHooks = AudioCapture.StartupTestHooks(
            prepare: {},
            startSystemAudio: {},
            startMicrophone: {},
            stopSystemAudio: {
                probe.withLock { $0.stopSystemAudioCount += 1 }
            },
            stopMicrophone: {
                probe.withLock { $0.stopMicrophoneCount += 1 }
            }
        )
        try await capture.start(folder: root, id: UUID())
        capture.enqueueSampleForTest(systemAudio: true, timestamp: 1.0)
        capture.enqueueSampleForTest(systemAudio: false, timestamp: 1.0)
        let result = try await capture.stop()
        try check(result.warning == nil, "Subsequent capture inherited writeError: \(result.warning ?? "")")
        try check(result.files.count == 2, "Subsequent capture did not write both tracks")
        try check(probe.withLock { $0.onFailureCalls.isEmpty }, "Unexpected onFailure during healthy subsequent capture")
    }

    @MainActor
    private static func testAppStateStartupHopFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-AppState-Hop-Race-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let state = AppState(rootURL: root)
        state.modelSetup.phase = .ready
        state.modelSetup.presented = false
        let capture = state.captureForTest
        defer { capture.startupTestHooks = nil }
        let probe = OSAllocatedUnfairLock(initialState: ProbeState())
        let expectedMessage = "Сбой захвата во время переключения потока"

        capture.startupTestHooks = AudioCapture.StartupTestHooks(
            prepare: {},
            startSystemAudio: {
                capture.enqueueSampleForTest(systemAudio: true, timestamp: 1.0)
            },
            startMicrophone: {},
            stopSystemAudio: {
                probe.withLock { $0.stopSystemAudioCount += 1 }
            },
            stopMicrophone: {
                probe.withLock { $0.stopMicrophoneCount += 1 }
            },
            afterStartupCheck: {
                capture.enqueueWriteFailureForTest(expectedMessage)
                for _ in 0..<400 {
                    let captured = await MainActor.run { state.startupCaptureFailureForTest != nil }
                    if captured {
                        probe.withLock { $0.hopCapturedFailure = true }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        )

        await state.startRecording()

        let snapshot = probe.withLock { $0 }
        try check(snapshot.hopCapturedFailure, "onFailure did not execute during the @MainActor startup hop")
        try check(!state.recording, "recording became true despite startupCaptureFailure")
        try check(!state.starting, "starting remained true after startup failure")
        try check(state.recordingMeetingID == nil && state.savingMeetingID == nil,
                  "activeMeeting was set despite startupCaptureFailure")
        try check(state.meetings.isEmpty, "Failed startup added a meeting to state.meetings")
        try check(state.message == expectedMessage, "AppState.message was not set to startupCaptureFailure")
        try check(state.startupCaptureFailureForTest == nil, "startupCaptureFailure was not cleared in defer")
        try check(snapshot.stopSystemAudioCount == 1 && snapshot.stopMicrophoneCount == 1,
                  "capture.stop() was not called after startupCaptureFailure")
        let remainingAudio = try FileManager.default.contentsOfDirectory(atPath: state.library.audioDirectory.path)
        try check(remainingAudio.isEmpty, "Startup hop failure left audio files behind: \(remainingAudio)")
        let remainingMeetings = try FileManager.default.contentsOfDirectory(atPath: state.library.meetingsDirectory.path)
        try check(remainingMeetings.isEmpty, "Startup hop failure left meeting draft behind: \(remainingMeetings)")
    }

    @MainActor
    private static func testAppStatePostStartFailureStopsRecording() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-AppState-PostStart-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let state = AppState(rootURL: root)
        state.modelSetup.phase = .ready
        state.modelSetup.presented = false
        let capture = state.captureForTest
        defer { capture.startupTestHooks = nil }
        let probe = OSAllocatedUnfairLock(initialState: ProbeState())

        capture.startupTestHooks = AudioCapture.StartupTestHooks(
            prepare: {},
            startSystemAudio: {
                capture.enqueueSampleForTest(systemAudio: true, timestamp: 1.0)
            },
            startMicrophone: {
                capture.enqueueSampleForTest(systemAudio: false, timestamp: 1.0)
            },
            stopSystemAudio: {
                probe.withLock { $0.stopSystemAudioCount += 1 }
            },
            stopMicrophone: {
                probe.withLock { $0.stopMicrophoneCount += 1 }
            }
        )

        await state.startRecording()
        guard state.recording, !state.starting, let meetingID = state.recordingMeetingID else {
            throw PisaError.message("Recording did not enter active state before post-start failure")
        }

        capture.enqueueWriteFailureForTest("Сбой во время активной записи")
        for _ in 0..<400 {
            let stopped = !state.recording && state.savingMeetingID == nil && !state.starting
            let tornDown = probe.withLock { $0.stopSystemAudioCount == 1 && $0.stopMicrophoneCount == 1 }
            if stopped && tornDown { break }
            try await Task.sleep(for: .milliseconds(5))
        }

        let snapshot = probe.withLock { $0 }
        try check(!state.recording && !state.starting, "Post-start onFailure did not stop active recording")
        try check(state.recordingMeetingID == nil && state.savingMeetingID == nil,
                  "activeMeeting remained set after post-start stopRecording")
        try check(snapshot.stopSystemAudioCount == 1 && snapshot.stopMicrophoneCount == 1,
                  "Post-start onFailure did not stop capture")
        try check(state.message != nil, "Post-start onFailure did not surface status message")
        try check(state.meetings.contains { $0.id == meetingID },
                  "Recorded audio meeting was lost on post-start failure")
        let saved = try state.library.read(meetingID)
        try check(saved.audioFiles.count == 2,
                  "Saved meeting did not retain both recorded tracks: \(saved.audioFiles)")
    }

    @MainActor
    private static func testAudioCaptureFlushesNormalizerOnStopAndMicrophoneSwitch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Capture-Flush-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let capture = AudioCapture()
        defer { capture.startupTestHooks = nil }
        capture.startupTestHooks = AudioCapture.StartupTestHooks(
            prepare: {},
            startSystemAudio: {},
            startMicrophone: {},
            stopSystemAudio: {},
            stopMicrophone: {}
        )

        let id = UUID()
        try await capture.start(folder: root, id: id)

        func makeTestPCM(frames: Int, sampleRate: Double, amplitude: Float = 0.05) throws -> AVAudioPCMBuffer {
            let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
            guard let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                  let channel = pcm.floatChannelData?[0] else {
                throw PisaError.message("Failed to allocate test PCM buffer")
            }
            pcm.frameLength = AVAudioFrameCount(frames)
            for index in 0..<frames {
                channel[index] = amplitude * sin(Float(index) * 0.05)
            }
            return pcm
        }

        let referenceMic = AudioBufferNormalizer()
        var micFramesBeforeFlush = 0
        for chunk in 0..<10 {
            let pcm = try makeTestPCM(frames: 320, sampleRate: 16_000)
            if let normalized = try referenceMic.normalize(pcm) {
                micFramesBeforeFlush += Int(normalized.frameLength)
            }
            capture.enqueueSampleForTest(frames: 320, sampleRate: 16_000, systemAudio: false, timestamp: 1.0 + Double(chunk) * 0.02)
        }
        let micTail = try referenceMic.flush()
        let micTailFrames = Int(micTail?.frameLength ?? 0)
        try check(micTailFrames > 0, "Expected non-empty resampler tail for 16 kHz -> 48 kHz")

        await capture.simulateMicrophoneSessionTeardownForTest()
        capture.enqueueSampleForTest(frames: 4_800, sampleRate: 48_000, systemAudio: false, timestamp: 1.2)

        let referenceSystem = AudioBufferNormalizer()
        var systemFramesBeforeFlush = 0
        for chunk in 0..<10 {
            let pcm = try makeTestPCM(frames: 480, sampleRate: 24_000)
            if let normalized = try referenceSystem.normalize(pcm) {
                systemFramesBeforeFlush += Int(normalized.frameLength)
            }
            capture.enqueueSampleForTest(frames: 480, sampleRate: 24_000, systemAudio: true, timestamp: 1.0 + Double(chunk) * 0.02)
        }
        let systemTail = try referenceSystem.flush()
        let systemTailFrames = Int(systemTail?.frameLength ?? 0)
        try check(systemTailFrames > 0, "Expected non-empty resampler tail for 24 kHz -> 48 kHz")

        let result = try await capture.stop()
        try check(result.warning == nil, "Capture flush test produced warning: \(result.warning ?? "")")
        try check(result.files.count == 2, "Capture flush test did not produce both tracks")

        let micFile = try AVAudioFile(forReading: root.appendingPathComponent("\(id.uuidString)-mic.caf"))
        let systemFile = try AVAudioFile(forReading: root.appendingPathComponent("\(id.uuidString)-remote.caf"))
        let expectedMicFrames = Int64(micFramesBeforeFlush + micTailFrames + 4_800)
        let expectedSystemFrames = Int64(systemFramesBeforeFlush + systemTailFrames)

        try check(micFile.length == expectedMicFrames,
                  "Microphone track lost resampler tail on switch: got \(micFile.length), expected \(expectedMicFrames)")
        try check(systemFile.length == expectedSystemFrames,
                  "System audio track lost resampler tail on stop: got \(systemFile.length), expected \(expectedSystemFrames)")
    }

    @MainActor static func run() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Pisa-Capture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tone = root.appendingPathComponent("tone.wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96000)!
        pcm.frameLength = 96000
        for i in 0..<96000 { pcm.floatChannelData![0][i] = 0.1 * sin(Float(i) * 2 * .pi * 440 / 48000) }
        let fixture = try AVAudioFile(forWriting: tone, settings: format.settings)
        try fixture.write(from: pcm); fixture.close()
        let capture = AudioCapture()
        var failure: String?
        capture.onFailure = { failure = $0 }
        for cycle in 1...2 {
            try await capture.prepare()
            try await capture.start(folder: root, id: UUID())
            let player = Process()
            player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            player.arguments = [tone.path]
            do {
                try player.run()
                try await Task.sleep(for: .seconds(3))
            } catch {
                if player.isRunning { player.terminate() }
                _ = try? await capture.stop()
                throw error
            }
            if player.isRunning { player.terminate() }
            let meters = await capture.meterSnapshot()
            let boundary = await capture.transcriptionBoundary()
            let result = try await capture.stop()
            guard failure == nil, result.warning == nil, result.files.count == 2,
                  let boundary, boundary.count == 2, boundary.allSatisfy({ $0.frames > 0 && $0.offset >= 0 }),
                  meters.system.peak > 0.01 else {
                throw PisaError.message("Capture cycle \(cycle) failed: \(failure ?? result.warning ?? "missing tracks or silent system audio")")
            }
            for name in result.files {
                let file = try AVAudioFile(forReading: root.appendingPathComponent(name))
                guard file.length > 0, result.offsets[name] != nil else { throw PisaError.message("Missing recorded frames or offset") }
            }
            print("CAPTURE_CYCLE \(cycle): two tracks, audible system audio, timestamps and restart verified")
        }
    }
}
