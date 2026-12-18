import Foundation
import AVFoundation
import CoreMedia
import CoreAudio
import os

struct CaptureMeterSample: Sendable {
    var peak: Float = 0
    var seconds: Double = 0
    var lastWrite: Double?
}
struct CaptureMeterSnapshot: Sendable {
    var microphone: CaptureMeterSample
    var system: CaptureMeterSample
    var microphoneName: String?
}
struct CaptureResult { var files: [String]; var offsets: [String: Double]; var duration: Double; var warning: String? }
private enum CaptureTrack { case audio, microphone }

private final class MicrophoneOutputRelay: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    weak var owner: AudioCapture?
    let session: AVCaptureSession

    init(owner: AudioCapture, session: AVCaptureSession) {
        self.owner = owner
        self.session = session
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        owner?.handleMicrophoneSampleBuffer(sampleBuffer, session: session)
    }
}

final class AudioCapture: NSObject, @unchecked Sendable {
    private static let rebindTimeoutSeconds: TimeInterval = 8.0
    private static let microphoneRetryIntervalMilliseconds = 300
    private static let systemAudioRetryIntervalMilliseconds = 250

    private var systemAudio: SystemAudioTap?
    private var systemAudioGeneration: UInt64 = 0
    private var systemAudioRetryWorkItem: DispatchWorkItem?
    private var systemAudioRetryDeadline: TimeInterval?

    private var microphoneSession: AVCaptureSession?
    private var microphoneRelay: MicrophoneOutputRelay?
    private var currentMicrophoneUniqueID: String?
    private var microphoneErrorObserver: NSObjectProtocol?
    private var deviceConnectedObserver: NSObjectProtocol?
    private var deviceDisconnectedObserver: NSObjectProtocol?
    private var defaultInputListenerBlock: AudioObjectPropertyListenerBlock?
    private var microphoneGeneration: UInt64 = 0
    private var microphoneRetryWorkItem: DispatchWorkItem?
    private var microphoneRetryDeadline: TimeInterval?
    private var isCapturing = false

    private let sessionQueue = DispatchQueue(label: "com.docomoz.pisa.microphone", qos: .userInitiated)
    private let queue = DispatchQueue(label: "com.docomoz.pisa.audio", qos: .userInitiated)
    private let microphoneNameQueue = DispatchQueue(label: "com.docomoz.pisa.microphone-name")
    private var activeMicrophoneName: String?
    private var writers: [CaptureTrack: AVAudioFile] = [:]
    private var normalizers: [CaptureTrack: AudioBufferNormalizer] = [:]
    private var paths: [CaptureTrack: URL] = [:]
    private var firstTimes: [CaptureTrack: Double] = [:]
    private var pendingFirstTimes: [CaptureTrack: Double] = [:]
    private var started = Date()
    private var writeError: Error?
    private var isStartingCapture = false
    private struct TrackDiagnostics {
        var receivedBuffers = 0
        var nonZeroBuffers = 0
        var writtenFrames: Int64 = 0
        var maxPeak: Float = 0
        var sumSquares: Double = 0
        var sampleCount: Int64 = 0
        var lastLogUptime: Double = 0
    }

    private static let diagnosticsLog = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.docomoz.pisa",
        category: "AudioDiagnostics"
    )
    private var meters: [CaptureTrack: CaptureMeterSample] = [:]
    private var trackDiagnostics: [CaptureTrack: TrackDiagnostics] = [:]
    var onFailure: ((String) -> Void)?
#if PISA_TESTS
    struct StartupTestHooks: @unchecked Sendable {
        var prepare: (@MainActor () async throws -> Void)?
        var startSystemAudio: (() async throws -> Void)?
        var startMicrophone: (() async throws -> Void)?
        var stopSystemAudio: (() async -> Void)?
        var stopMicrophone: (() async -> Void)?
        var afterStartupCheck: (() async -> Void)?
    }
    var startupTestHooks: StartupTestHooks?
#endif

    @MainActor
    func prepare() async throws {
#if PISA_TESTS
        if let hook = startupTestHooks?.prepare {
            try await hook()
            return
        }
#endif
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CapturePermission.microphone }
    }

    func start(folder: URL, id: UUID) async throws {
        let targetPaths: [CaptureTrack: URL] = [
            .audio: folder.appendingPathComponent("\(id.uuidString)-remote.caf"),
            .microphone: folder.appendingPathComponent("\(id.uuidString)-mic.caf")
        ]
        await withCheckedContinuation { continuation in
            queue.async {
                self.paths = targetPaths
                self.writers = [:]
                self.normalizers = [
                    .audio: AudioBufferNormalizer(),
                    .microphone: AudioBufferNormalizer()
                ]
                self.firstTimes = [:]
                self.pendingFirstTimes = [:]
                self.writeError = nil
                self.meters = [:]
                self.trackDiagnostics = [:]
                self.started = Date()
                self.isStartingCapture = true
                continuation.resume()
            }
        }
        await setCapturing(true)
        do {
            try await startSystemAudio()
            try await startMicrophone()
            if let startupWriteError = await finishStartupAndCheckWriteError() {
                throw startupWriteError
            }
#if PISA_TESTS
            await startupTestHooks?.afterStartupCheck?()
#endif
        } catch {
            await setCapturing(false)
            await stopSystemAudio()
            await stopMicrophone()
            // Startup can already have delivered samples; close and remove this failed take.
            await withCheckedContinuation { continuation in
                queue.async {
                    self.isStartingCapture = false
                    for writer in self.writers.values { writer.close() }
                    self.writers = [:]
                    self.normalizers = [:]
                    for path in self.paths.values { try? FileManager.default.removeItem(at: path) }
                    self.paths = [:]
                    self.firstTimes = [:]
                    self.pendingFirstTimes = [:]
                    self.writeError = nil
                    self.meters = [:]
                    self.trackDiagnostics = [:]
                    continuation.resume()
                }
            }
            throw error
        }
    }

    func currentWriteFailureMessage() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.writeError?.localizedDescription)
            }
        }
    }

    private func finishStartupAndCheckWriteError() async -> Error? {
        await withCheckedContinuation { continuation in
            queue.async {
                self.isStartingCapture = false
                continuation.resume(returning: self.writeError)
            }
        }
    }

    private func setCapturing(_ active: Bool) async {
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                self.isCapturing = active
                self.systemAudioGeneration &+= 1
                self.microphoneGeneration &+= 1
                self.systemAudioRetryWorkItem?.cancel()
                self.systemAudioRetryWorkItem = nil
                self.systemAudioRetryDeadline = nil
                self.microphoneRetryWorkItem?.cancel()
                self.microphoneRetryWorkItem = nil
                self.microphoneRetryDeadline = nil
                continuation.resume()
            }
        }
    }

    private func startSystemAudio() async throws {
#if PISA_TESTS
        if let hook = startupTestHooks?.startSystemAudio {
            try await hook()
            return
        }
#endif
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async {
                do {
                    let tap = SystemAudioTap()
                    try tap.start(queue: self.queue, listenerQueue: self.sessionQueue, onNeedsRestart: { [weak self] in
                        self?.sessionQueue.async {
                            self?.restartSystemAudioIfNeeded()
                        }
                    }) { [weak self] pcm, time in
                        self?.write(pcm, type: .audio, timestamp: time)
                    }
                    self.systemAudio = tap
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    private func stopSystemAudio() async {
#if PISA_TESTS
        if let hook = startupTestHooks?.stopSystemAudio {
            await hook()
            return
        }
#endif
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                self.systemAudioGeneration &+= 1
                self.systemAudioRetryWorkItem?.cancel()
                self.systemAudioRetryWorkItem = nil
                self.systemAudioRetryDeadline = nil
                self.systemAudio?.stop()
                self.systemAudio = nil
                self.queue.async { continuation.resume() }
            }
        }
    }

    private func restartSystemAudioIfNeeded() {
        guard isCapturing else { return }
        systemAudioRetryWorkItem?.cancel()
        systemAudioRetryWorkItem = nil
        systemAudioGeneration &+= 1
        let generation = systemAudioGeneration

        systemAudio?.stop()
        systemAudio = nil
        queue.async {
            self.flushNormalizer(for: .audio)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if systemAudioRetryDeadline == nil {
            systemAudioRetryDeadline = now + Self.rebindTimeoutSeconds
        }

        do {
            let tap = SystemAudioTap()
            try tap.start(queue: queue, listenerQueue: sessionQueue, onNeedsRestart: { [weak self] in
                self?.sessionQueue.async {
                    self?.restartSystemAudioIfNeeded()
                }
            }) { [weak self] pcm, time in
                self?.write(pcm, type: .audio, timestamp: time)
            }
            systemAudio = tap
            systemAudioRetryDeadline = nil
        } catch CapturePermission.systemAudio {
            systemAudioRetryDeadline = nil
            reportFailure(CapturePermission.systemAudio.localizedDescription, error: CapturePermission.systemAudio)
        } catch {
            let remaining = (systemAudioRetryDeadline ?? now) - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else {
                systemAudioRetryDeadline = nil
                reportFailure(L("Системный звук отключился и не восстановился. Запись остановлена, полученное аудио сохранено"), error: error)
                return
            }
            let workItem = DispatchWorkItem { [weak self] in
                guard let self, self.isCapturing, self.systemAudioGeneration == generation else { return }
                self.restartSystemAudioIfNeeded()
            }
            systemAudioRetryWorkItem = workItem
            sessionQueue.asyncAfter(deadline: .now() + .milliseconds(Self.systemAudioRetryIntervalMilliseconds), execute: workItem)
        }
    }

    private func startMicrophone() async throws {
#if PISA_TESTS
        if let hook = startupTestHooks?.startMicrophone {
            try await hook()
            return
        }
#endif
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async {
                do {
                    let coreUID = Self.coreAudioDefaultInputUID()
                    guard let device = self.targetMicrophoneDevice(coreUID: coreUID, allowDefaultFallback: true) else {
                        throw PisaError.message(L("Не найден микрофон. Подключите его и повторите запись"))
                    }
                    try self.bindMicrophone(device: device)
                    self.installMicrophoneObservers()
                    continuation.resume()
                } catch {
                    self.removeMicrophoneObservers()
                    self.teardownMicrophoneSession(resetNormalizer: false)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func stopMicrophone() async {
#if PISA_TESTS
        if let hook = startupTestHooks?.stopMicrophone {
            await hook()
            return
        }
#endif
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                self.isCapturing = false
                self.microphoneGeneration &+= 1
                self.removeMicrophoneObservers()
                self.teardownMicrophoneSession(resetNormalizer: true)
                // Drain queued microphone callbacks before releasing their synchronization clock.
                self.queue.async {
                    continuation.resume()
                }
            }
        }
    }

    private func bindMicrophone(device: AVCaptureDevice) throws {
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        let relay = MicrophoneOutputRelay(owner: self, session: session)
        output.setSampleBufferDelegate(relay, queue: queue)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw PisaError.message(Lfmt("Не удалось подключить микрофон «%@»", device.localizedName))
        }
        session.beginConfiguration()
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()

        let observer = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] notification in
            let error = notification.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.sessionQueue.async {
                guard let self, self.isCapturing, self.microphoneSession === session else { return }
                self.rebindMicrophoneIfNeeded(force: true, triggerError: error)
            }
        }

        session.startRunning()
        guard session.isRunning else {
            NotificationCenter.default.removeObserver(observer)
            relay.owner = nil
            throw PisaError.message(Lfmt("Не удалось запустить микрофон «%@»", device.localizedName))
        }

        microphoneErrorObserver = observer
        microphoneSession = session
        microphoneRelay = relay
        currentMicrophoneUniqueID = device.uniqueID
        microphoneNameQueue.sync { activeMicrophoneName = device.localizedName }
    }

    private func teardownMicrophoneSession(resetNormalizer: Bool) {
        if let observer = microphoneErrorObserver {
            NotificationCenter.default.removeObserver(observer)
            microphoneErrorObserver = nil
        }
        microphoneSession?.stopRunning()
        microphoneRelay?.owner = nil
        microphoneRelay = nil
        microphoneSession = nil
        currentMicrophoneUniqueID = nil
        microphoneNameQueue.sync { activeMicrophoneName = nil }
        if resetNormalizer {
            queue.async {
                self.flushNormalizer(for: .microphone)
            }
        }
    }

    private func installMicrophoneObservers() {
        removeMicrophoneObservers()

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, self.isCapturing else { return }
            self.rebindMicrophoneIfNeeded(force: false)
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, sessionQueue, block) == noErr {
            defaultInputListenerBlock = block
        }

        deviceDisconnectedObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let device = notification.object as? AVCaptureDevice
            guard device?.hasMediaType(.audio) ?? true else { return }
            let disconnectedID = device?.uniqueID
            self?.sessionQueue.async {
                guard let self, self.isCapturing else { return }
                let force = disconnectedID != nil && disconnectedID == self.currentMicrophoneUniqueID
                self.rebindMicrophoneIfNeeded(force: force)
            }
        }

        deviceConnectedObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let device = notification.object as? AVCaptureDevice
            guard device?.hasMediaType(.audio) ?? true else { return }
            self?.sessionQueue.async {
                guard let self, self.isCapturing else { return }
                self.rebindMicrophoneIfNeeded(force: false)
            }
        }
    }

    private func removeMicrophoneObservers() {
        microphoneRetryWorkItem?.cancel()
        microphoneRetryWorkItem = nil
        microphoneRetryDeadline = nil

        if let block = defaultInputListenerBlock {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, sessionQueue, block)
            defaultInputListenerBlock = nil
        }
        if let observer = deviceDisconnectedObserver {
            NotificationCenter.default.removeObserver(observer)
            deviceDisconnectedObserver = nil
        }
        if let observer = deviceConnectedObserver {
            NotificationCenter.default.removeObserver(observer)
            deviceConnectedObserver = nil
        }
    }

    private func rebindMicrophoneIfNeeded(force: Bool = false, triggerError: NSError? = nil) {
        guard isCapturing else { return }
        let coreUID = Self.coreAudioDefaultInputUID()
        let defaultDevice = AVCaptureDevice.default(for: .audio)
        let currentRunning = microphoneSession?.isRunning ?? false
        let previousID = currentMicrophoneUniqueID
        if !force,
           currentRunning,
           let previousID,
           (coreUID == nil || coreUID == previousID),
           defaultDevice?.uniqueID == previousID {
            return
        }

        microphoneRetryWorkItem?.cancel()
        microphoneRetryWorkItem = nil
        microphoneGeneration &+= 1
        let generation = microphoneGeneration

        teardownMicrophoneSession(resetNormalizer: true)

        let now = ProcessInfo.processInfo.systemUptime
        let deadline = microphoneRetryDeadline ?? (now + Self.rebindTimeoutSeconds)
        microphoneRetryDeadline = deadline
        let allowDefaultFallback = coreUID == nil || coreUID == previousID || now >= (deadline - 6.5)

        if let device = targetMicrophoneDevice(coreUID: coreUID, allowDefaultFallback: allowDefaultFallback) {
            do {
                try bindMicrophone(device: device)
                microphoneRetryDeadline = nil
                return
            } catch {
                teardownMicrophoneSession(resetNormalizer: true)
            }
        }

        let remaining = (microphoneRetryDeadline ?? now) - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else {
            microphoneRetryDeadline = nil
            reportFailure(L("Микрофон отключился и не восстановился. Запись остановлена, полученное аудио сохранено"), error: triggerError)
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.isCapturing, self.microphoneGeneration == generation else { return }
            self.rebindMicrophoneIfNeeded(force: true, triggerError: triggerError)
        }
        microphoneRetryWorkItem = workItem
        sessionQueue.asyncAfter(deadline: .now() + .milliseconds(Self.microphoneRetryIntervalMilliseconds), execute: workItem)
    }

    private func targetMicrophoneDevice(coreUID: String?, allowDefaultFallback: Bool) -> AVCaptureDevice? {
        if let coreUID,
           let device = AVCaptureDevice(uniqueID: coreUID),
           device.hasMediaType(.audio),
           !device.isSuspended {
            return device
        }
        if allowDefaultFallback,
           let fallback = AVCaptureDevice.default(for: .audio),
           !fallback.isSuspended {
            return fallback
        }
        return nil
    }

    private static func coreAudioDefaultInputUID() -> String? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown else {
            return nil
        }
        var uidRef: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var uidAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &uidAddress, 0, nil, &uidSize, &uidRef) == noErr,
              let uid = uidRef?.takeRetainedValue() as String?,
              !uid.isEmpty else {
            return nil
        }
        return uid
    }

    fileprivate func handleMicrophoneSampleBuffer(_ sampleBuffer: CMSampleBuffer, session: AVCaptureSession) {
        let time: CMTime
        if let clock = session.synchronizationClock {
            time = CMSyncConvertTime(sampleBuffer.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock())
        } else {
            time = sampleBuffer.presentationTimeStamp
        }
        write(sampleBuffer, type: .microphone, timestamp: time.seconds)
    }

    func meterSnapshot() async -> CaptureMeterSnapshot {
        await withCheckedContinuation { continuation in
            queue.async {
                let mic = self.meters[.microphone] ?? CaptureMeterSample()
                let system = self.meters[.audio] ?? CaptureMeterSample()
                self.meters[.microphone]?.peak = 0
                self.meters[.audio]?.peak = 0
                let name = self.microphoneNameQueue.sync { self.activeMicrophoneName }
                continuation.resume(returning: CaptureMeterSnapshot(microphone: mic, system: system, microphoneName: name))
            }
        }
    }

    /// Publish completed writes only; copying is performed elsewhere and never
    /// blocks this queue. Wait for both tracks so AEC never runs ahead of its
    /// reference, including when the system source omits silent buffers.
    func transcriptionBoundary(requireBoth: Bool = true) async -> [CaptureTrackBoundary]? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard let first = self.firstTimes.values.min() else {
                    continuation.resume(returning: nil); return
                }
                let tracks: [CaptureTrackBoundary] = [CaptureTrack.microphone, .audio].compactMap { type in
                    guard let writer = self.writers[type], let url = self.paths[type], let time = self.firstTimes[type] else { return nil }
                    return CaptureTrackBoundary(url: url, offset: time - first, frames: writer.length, sampleRate: writer.processingFormat.sampleRate)
                }
                continuation.resume(returning: requireBoth && tracks.count != 2 ? nil : tracks)
            }
        }
    }

    private func rms(_ pcm: AVAudioPCMBuffer) -> Float {
        let count = Int(pcm.frameLength)
        guard count > 0 else { return 0 }
        var sum: Double = 0
        for channel in 0..<Int(pcm.format.channelCount) {
            for frame in 0..<count {
                let index = frame * pcm.stride
                let value: Double
                if let samples = pcm.floatChannelData { value = Double(samples[channel][index]) }
                else if let samples = pcm.int16ChannelData { value = Double(samples[channel][index]) / 32768 }
                else if let samples = pcm.int32ChannelData { value = Double(samples[channel][index]) / 2147483648 }
                else { return 0 }
                if value.isFinite { sum += value * value }
            }
        }
        return Float(sqrt(sum / Double(count * Int(pcm.format.channelCount))))
    }

    func stop() async throws -> CaptureResult {
        await setCapturing(false)
        await stopSystemAudio()
        await stopMicrophone()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.isStartingCapture = false
                self.flushNormalizer(for: .audio)
                self.flushNormalizer(for: .microphone)
                for writer in self.writers.values { writer.close() }
                self.writers = [:]
                self.normalizers = [:]
                self.pendingFirstTimes = [:]
                let minimum = self.firstTimes.values.min() ?? 0
                let files = self.paths.values.filter { FileManager.default.fileExists(atPath: $0.path) }.map(\.lastPathComponent).sorted()
                var offsets: [String: Double] = [:]
                for (type, time) in self.firstTimes { if let name = self.paths[type]?.lastPathComponent { offsets[name] = time - minimum } }
                self.logDiagnosticsSummary(reason: "stop", duration: Date().timeIntervalSince(self.started))
                continuation.resume(returning: CaptureResult(files: files, offsets: offsets, duration: Date().timeIntervalSince(self.started), warning: self.writeError?.localizedDescription))
            }
        }
    }

    private func reportFailure(_ message: String, error: Error? = nil) {
        queue.async {
            self.recordWriteFailure(error ?? PisaError.message(message), displayMessage: message)
        }
    }

    private func recordWriteFailure(_ error: Error, displayMessage: String? = nil) {
        guard writeError == nil else { return }
        let reportedError: Error
        if error is CapturePermission {
            reportedError = error
        } else if let displayMessage {
            reportedError = PisaError.message(displayMessage)
        } else {
            reportedError = error
        }
        writeError = reportedError
        if !isStartingCapture {
            onFailure?(displayMessage ?? reportedError.localizedDescription)
        }
    }

#if PISA_TESTS
    func enqueueSampleForTest(frames: Int = 1024, sampleRate: Double = 48_000, amplitude: Float = 0.05, systemAudio: Bool = false, timestamp: Double) {
        queue.async {
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
                  let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
            pcm.frameLength = AVAudioFrameCount(frames)
            if let channel = pcm.floatChannelData?[0] {
                for index in 0..<frames {
                    channel[index] = amplitude * sin(Float(index) * 0.05)
                }
            }
            self.write(pcm, type: systemAudio ? .audio : .microphone, timestamp: timestamp)
        }
    }

    func enqueueWriteFailureForTest(_ message: String) {
        queue.async {
            self.recordWriteFailure(PisaError.message(message), displayMessage: message)
        }
    }

    func simulateMicrophoneSessionTeardownForTest() async {
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                self.teardownMicrophoneSession(resetNormalizer: true)
                self.queue.async {
                    continuation.resume()
                }
            }
        }
    }
#endif

    private func write(_ sampleBuffer: CMSampleBuffer, type: CaptureTrack, timestamp: Double) {
        guard (type == .audio || type == .microphone), sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer), let desc = sampleBuffer.formatDescription else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: desc)
        do {
            guard timestamp.isFinite else { throw PisaError.message(L("Источник звука передал некорректное время. Запись остановлена, полученное аудио сохранено")) }
            let listSize = MemoryLayout<AudioBufferList>.size + max(0, Int(format.channelCount) - 1) * MemoryLayout<AudioBuffer>.size
            let raw = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
            let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
            defer { raw.deallocate() }
            var block: CMBlockBuffer?
            let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: list, bufferListSize: listSize, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: UInt32(kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment), blockBufferOut: &block)
            guard status == noErr, let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: UnsafePointer(list), deallocator: nil) else { return }
            withExtendedLifetime(block) { write(pcm, type: type, timestamp: timestamp) }
        } catch { recordWriteFailure(error) }
    }

    private func write(_ pcm: AVAudioPCMBuffer, type: CaptureTrack, timestamp: Double) {
        guard writeError == nil, paths[type] != nil else { return }
        do {
            guard timestamp.isFinite else { throw PisaError.message(L("Источник звука передал некорректное время. Запись остановлена, полученное аудио сохранено")) }
            let normalizer: AudioBufferNormalizer
            if let existing = normalizers[type] {
                normalizer = existing
            } else {
                let created = AudioBufferNormalizer()
                normalizers[type] = created
                normalizer = created
            }
            guard let normalized = try normalizer.normalize(pcm), normalized.frameLength > 0 else {
                if pcm.frameLength > 0, writers[type] == nil, firstTimes[type] == nil, pendingFirstTimes[type] == nil {
                    pendingFirstTimes[type] = timestamp
                }
                return
            }
            let format = normalized.format
            guard let writer = try ensureWriter(for: type, format: format, timestamp: timestamp),
                  let first = firstTimes[type] else { return }
            let hostNow = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            let trackKind: AudioTrackKind = type == .microphone ? .microphone : .systemAudio
            let action = AudioTimeline.action(
                track: trackKind,
                timestamp: timestamp,
                firstTimestamp: first,
                hostNow: hostNow,
                framesWritten: writer.length,
                bufferFrameCount: Int(normalized.frameLength),
                sampleRate: format.sampleRate
            )
            switch action {
            case .ignore:
                return
            case .reject(let message):
                throw PisaError.message(message)
            case .write(let leadingSilenceFrames, let skipPrefixFrames):
                if leadingSilenceFrames > 0 {
                    try writeSilence(frames: leadingSilenceFrames, format: format, to: writer)
                }
                let bufferToWrite: AVAudioPCMBuffer
                if skipPrefixFrames > 0 {
                    guard let trimmed = Self.slice(normalized, droppingFirst: skipPrefixFrames) else { return }
                    bufferToWrite = trimmed
                } else {
                    bufferToWrite = normalized
                }
                try writer.write(from: bufferToWrite)
                updateMeter(for: type, buffer: bufferToWrite, writer: writer, sampleRate: format.sampleRate)
            }
        } catch { recordWriteFailure(error) }
    }

    private func ensureWriter(for type: CaptureTrack, format: AVAudioFormat, timestamp: @autoclosure () -> Double) throws -> AVAudioFile? {
        if let existing = writers[type] {
            return existing
        }
        guard let path = paths[type] else { return nil }
        let writer = try AVAudioFile(forWriting: path, settings: format.settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        writers[type] = writer
        firstTimes[type] = pendingFirstTimes.removeValue(forKey: type) ?? timestamp()
        return writer
    }

    private func updateMeter(for type: CaptureTrack, buffer: AVAudioPCMBuffer, writer: AVAudioFile, sampleRate: Double) {
        let level = rms(buffer)
        let now = ProcessInfo.processInfo.systemUptime
        var meter = meters[type] ?? CaptureMeterSample()
        meter.peak = max(meter.peak, level)
        meter.seconds = Double(writer.length) / sampleRate
        meter.lastWrite = now
        meters[type] = meter

        var diag = trackDiagnostics[type] ?? TrackDiagnostics(lastLogUptime: now)
        diag.receivedBuffers += 1
        if level > 1e-6 { diag.nonZeroBuffers += 1 }
        diag.writtenFrames = writer.length
        diag.maxPeak = max(diag.maxPeak, level)
        let samples = Int64(buffer.frameLength) * Int64(max(1, Int(buffer.format.channelCount)))
        diag.sumSquares += Double(level) * Double(level) * Double(samples)
        diag.sampleCount += samples
        if now - diag.lastLogUptime >= 30 {
            diag.lastLogUptime = now
            trackDiagnostics[type] = diag
            logDiagnosticsSummary(reason: "periodic", duration: Date().timeIntervalSince(started))
        } else {
            trackDiagnostics[type] = diag
        }
    }

    private func logDiagnosticsSummary(reason: String, duration: Double) {
        let mic = trackDiagnostics[.microphone] ?? TrackDiagnostics()
        let sys = trackDiagnostics[.audio] ?? TrackDiagnostics()
        let micRMS = mic.sampleCount > 0 ? sqrt(mic.sumSquares / Double(mic.sampleCount)) : 0
        let sysRMS = sys.sampleCount > 0 ? sqrt(sys.sumSquares / Double(sys.sampleCount)) : 0
        let delta: Double
        if let micFirst = firstTimes[.microphone], let sysFirst = firstTimes[.audio] {
            delta = sysFirst - micFirst
        } else {
            delta = .nan
        }
        Self.diagnosticsLog.notice(
            "capture[\(reason, privacy: .public)] dur=\(duration, format: .fixed(precision: 1))s delta=\(delta, format: .fixed(precision: 3))s mic(buf=\(mic.receivedBuffers),nz=\(mic.nonZeroBuffers),frames=\(mic.writtenFrames),rms=\(micRMS, format: .fixed(precision: 4)),peak=\(mic.maxPeak, format: .fixed(precision: 4))) sys(buf=\(sys.receivedBuffers),nz=\(sys.nonZeroBuffers),frames=\(sys.writtenFrames),rms=\(sysRMS, format: .fixed(precision: 4)),peak=\(sys.maxPeak, format: .fixed(precision: 4)))"
        )
    }

    private func flushNormalizer(for type: CaptureTrack) {
        guard let normalizer = normalizers[type] else { return }
        guard writeError == nil else {
            normalizer.reset()
            pendingFirstTimes.removeValue(forKey: type)
            return
        }
        do {
            guard let tail = try normalizer.flush(), tail.frameLength > 0 else {
                pendingFirstTimes.removeValue(forKey: type)
                return
            }
            guard let writer = try ensureWriter(
                for: type,
                format: tail.format,
                timestamp: CMClockGetTime(CMClockGetHostTimeClock()).seconds
            ) else { return }
            try writer.write(from: tail)
            updateMeter(for: type, buffer: tail, writer: writer, sampleRate: tail.format.sampleRate)
        } catch {
            recordWriteFailure(error)
        }
    }

    private func writeSilence(frames: Int64, format: AVAudioFormat, to writer: AVAudioFile) throws {
        guard frames > 0, let zero = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096) else { return }
        zero.frameLength = 4096
        for buffer in UnsafeMutableAudioBufferListPointer(zero.mutableAudioBufferList) {
            if let data = buffer.mData {
                memset(data, 0, Int(buffer.mDataByteSize))
            }
        }
        var remaining = frames
        while remaining > 0 {
            let count = AVAudioFrameCount(min(remaining, 4096))
            zero.frameLength = count
            try writer.write(from: zero)
            remaining -= Int64(count)
        }
    }

    private static func slice(_ buffer: AVAudioPCMBuffer, droppingFirst skip: Int) -> AVAudioPCMBuffer? {
        let total = Int(buffer.frameLength)
        let keep = total - skip
        guard skip >= 0, keep > 0 else { return nil }
        guard skip > 0 else { return buffer }
        guard let trimmed = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(keep)),
              let src = buffer.floatChannelData?[0],
              let dst = trimmed.floatChannelData?[0] else { return nil }
        trimmed.frameLength = AVAudioFrameCount(keep)
        dst.update(from: src.advanced(by: skip), count: keep)
        return trimmed
    }
}

enum CallAudioProbeResult: Equatable, Sendable {
    case active(inspectedProcesses: Int)
    case inactive(inspectedProcesses: Int)
    case unavailable(status: OSStatus, stage: String)
}

/// Process-level audio state; no screen inspection, keystrokes, or window titles.
enum CallAudioProbe {
    static func probe() -> CallAudioProbeResult {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        let sizeStatus = AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size)
        guard sizeStatus == noErr else { return .unavailable(status: sizeStatus, stage: "process_list_size") }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        let listStatus = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes)
        guard listStatus == noErr else { return .unavailable(status: listStatus, stage: "process_list_data") }
        let ownPrefix = Bundle.main.bundleIdentifier ?? "com.docomoz.pisa"
        var inspectedProcesses = 0
        var firstFailureStatus: OSStatus = noErr
        var firstFailureStage = ""
        for process in processes {
            var bundle: CFString = "" as CFString
            var bundleSize = UInt32(MemoryLayout<CFString>.size)
            var property = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let bundleStatus = AudioObjectGetPropertyData(process, &property, 0, nil, &bundleSize, &bundle)
            guard bundleStatus == noErr else {
                if firstFailureStatus == noErr {
                    firstFailureStatus = bundleStatus
                    firstFailureStage = "process_bundle_id"
                }
                continue
            }
            let bundleID = bundle as String
            guard !bundleID.isEmpty, !bundleID.hasPrefix(ownPrefix) else { continue }
            // Microphone use is a heuristic for calls, including browser calls. Playback alone must not start recording.
            property.mSelector = kAudioProcessPropertyIsRunningInput
            var running: UInt32 = 0
            var count = UInt32(MemoryLayout<UInt32>.size)
            let inputStatus = AudioObjectGetPropertyData(process, &property, 0, nil, &count, &running)
            guard inputStatus == noErr else {
                if firstFailureStatus == noErr {
                    firstFailureStatus = inputStatus
                    firstFailureStage = "process_is_running_input"
                }
                continue
            }
            inspectedProcesses += 1
            if running != 0 { return .active(inspectedProcesses: inspectedProcesses) }
        }
        if !processes.isEmpty, inspectedProcesses == 0, firstFailureStatus != noErr {
            return .unavailable(status: firstFailureStatus, stage: firstFailureStage)
        }
        return .inactive(inspectedProcesses: inspectedProcesses)
    }

    static func isActive() -> Bool {
        if case .active = probe() { return true }
        return false
    }
}


enum CapturePermission: Error, LocalizedError {
    case microphone, systemAudio
    var errorDescription: String? {
        switch self {
        case .microphone: return L("Нет доступа к микрофону. Включите Pisa в Системных настройках → Конфиденциальность и безопасность → Микрофон, затем повторите запись.")
        case .systemAudio: return L("Нет доступа к звуку собеседников. Включите Pisa в Системных настройках → Конфиденциальность и безопасность → Запись экрана и системного аудио → Только запись системного аудио, затем повторите запись.")
        }
    }
    var settingsURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?" + (self == .systemAudio ? "Privacy_ScreenCapture" : "Privacy_Microphone"))!
    }
}
