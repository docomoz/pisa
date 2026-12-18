import AVFoundation
import CoreAudio
import Foundation
import os

/// Audio-only HAL input. Lifecycle calls run on AudioCapture's session queue;
/// samples are consumed synchronously on its writer queue while HAL owns them.
final class SystemAudioTap: @unchecked Sendable {
    private struct PropertyListener {
        let objectID: AudioObjectID
        var address: AudioObjectPropertyAddress
        let queue: DispatchQueue
        let block: AudioObjectPropertyListenerBlock
    }

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private var listeners: [PropertyListener] = []

    func start(
        queue: DispatchQueue,
        listenerQueue: DispatchQueue? = nil,
        onNeedsRestart: (@Sendable () -> Void)? = nil,
        receive: @escaping @Sendable (AVAudioPCMBuffer, Double) -> Void
    ) throws {
        do {
            var pid = ProcessInfo.processInfo.processIdentifier
            var ownProcess = AudioObjectID(kAudioObjectUnknown)
            var address = property(kAudioHardwarePropertyTranslatePIDToProcessObject)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &ownProcess))
            guard ownProcess != kAudioObjectUnknown else { throw PisaError.message(L("Не удалось исключить звук Pisa из записи")) }

            let description = CATapDescription(monoGlobalTapButExcludeProcesses: [ownProcess])
            description.name = "Pisa · Системный звук"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap))

            var asbd = AudioStreamBasicDescription()
            address = property(kAudioTapPropertyFormat)
            size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &asbd))
            guard let format = AVAudioFormat(streamDescription: &asbd),
                  format.sampleRate > 0,
                  format.channelCount > 0,
                  asbd.mBytesPerFrame > 0 else {
                throw PisaError.message(L("Системный звук передал неподдерживаемый формат"))
            }
            let aggregate: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Pisa · Системный звук",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]]
            ]
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device))

            let dispatchQueue = listenerQueue ?? queue
            let restartSignal = OSAllocatedUnfairLock(initialState: false)
            let triggerRestart: @Sendable () -> Void = {
                guard let onNeedsRestart else { return }
                let shouldFire = restartSignal.withLock { fired -> Bool in
                    guard !fired else { return false }
                    fired = true
                    return true
                }
                if shouldFire {
                    dispatchQueue.async(execute: onNeedsRestart)
                }
            }

            if onNeedsRestart != nil {
                installListeners(tapID: tap, deviceID: device, initialASBD: asbd, queue: dispatchQueue, triggerRestart: triggerRestart)
            }

            let expectedBytesPerFrame = Int(asbd.mBytesPerFrame)
            let expectedChannels = format.channelCount
            let expectedBufferCount = format.isInterleaved ? 1 : Int(expectedChannels)

            try check(AudioDeviceCreateIOProcIDWithBlock(&ioProc, device, queue) { _, input, time, _, _ in
                let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                guard bufferList.count == expectedBufferCount,
                      let first = bufferList.first,
                      first.mData != nil,
                      first.mDataByteSize > 0 else { return }
                guard Int(first.mDataByteSize) % expectedBytesPerFrame == 0,
                      (!format.isInterleaved || first.mNumberChannels == expectedChannels) else {
                    triggerRestart()
                    return
                }
                let expectedFrameCount = UInt32(Int(first.mDataByteSize) / expectedBytesPerFrame)
                guard expectedFrameCount > 0,
                      let pcm = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil) else {
                    triggerRestart()
                    return
                }
                if pcm.frameLength != expectedFrameCount {
                    guard expectedFrameCount <= pcm.frameCapacity else {
                        triggerRestart()
                        return
                    }
                    pcm.frameLength = expectedFrameCount
                }
                guard pcm.frameLength > 0 else { return }
                // The microphone is converted to this same monotonic host clock.
                let seconds = time.pointee.mFlags.contains(.hostTimeValid)
                    ? AVAudioTime.seconds(forHostTime: time.pointee.mHostTime) : .nan
                receive(pcm, seconds)
            })
            try check(AudioDeviceStart(device, ioProc))
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        removeListeners()
        if let ioProc {
            AudioDeviceStop(device, ioProc)
            AudioDeviceDestroyIOProcID(device, ioProc)
        }
        ioProc = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        device = AudioObjectID(kAudioObjectUnknown)
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    private func installListeners(
        tapID: AudioObjectID,
        deviceID: AudioObjectID,
        initialASBD: AudioStreamBasicDescription,
        queue: DispatchQueue,
        triggerRestart: @escaping @Sendable () -> Void
    ) {
        addListener(to: tapID, selector: kAudioTapPropertyFormat, queue: queue) { [weak self] in
            guard let self, self.tap == tapID else { return }
            if !self.tapFormatMatches(tapID: tapID, expected: initialASBD) {
                triggerRestart()
            }
        }
        addListener(to: deviceID, selector: kAudioDevicePropertyDeviceIsAlive, queue: queue) { [weak self] in
            guard let self, self.device == deviceID else { return }
            if !self.deviceIsAlive(deviceID: deviceID) {
                triggerRestart()
            }
        }
        addListener(to: deviceID, selector: kAudioDevicePropertyNominalSampleRate, queue: queue) { [weak self] in
            guard let self, self.device == deviceID else { return }
            if !self.nominalSampleRateMatches(deviceID: deviceID, expected: initialASBD.mSampleRate) {
                triggerRestart()
            }
        }
        addListener(to: AudioObjectID(kAudioObjectSystemObject), selector: kAudioHardwarePropertyDefaultOutputDevice, queue: queue) { [weak self] in
            guard let self, self.tap == tapID, self.device == deviceID else { return }
            if !self.deviceIsAlive(deviceID: deviceID) || !self.tapFormatMatches(tapID: tapID, expected: initialASBD) {
                triggerRestart()
            }
        }
    }

    private func addListener(
        to objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        queue: DispatchQueue,
        handler: @escaping @Sendable () -> Void
    ) {
        var address = property(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            handler()
        }
        if AudioObjectAddPropertyListenerBlock(objectID, &address, queue, block) == noErr {
            listeners.append(PropertyListener(objectID: objectID, address: address, queue: queue, block: block))
        }
    }

    private func removeListeners() {
        for var listener in listeners {
            AudioObjectRemovePropertyListenerBlock(listener.objectID, &listener.address, listener.queue, listener.block)
        }
        listeners.removeAll()
    }

    private func tapFormatMatches(tapID: AudioObjectID, expected: AudioStreamBasicDescription) -> Bool {
        var current = AudioStreamBasicDescription()
        var address = property(kAudioTapPropertyFormat)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &current) == noErr else { return false }
        return current.mSampleRate == expected.mSampleRate
            && current.mChannelsPerFrame == expected.mChannelsPerFrame
            && current.mBytesPerFrame == expected.mBytesPerFrame
            && current.mFormatFlags == expected.mFormatFlags
            && current.mFormatID == expected.mFormatID
    }

    private func deviceIsAlive(deviceID: AudioObjectID) -> Bool {
        var alive: UInt32 = 0
        var address = property(kAudioDevicePropertyDeviceIsAlive)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr else { return false }
        return alive != 0
    }

    private func nominalSampleRateMatches(deviceID: AudioObjectID, expected: Float64) -> Bool {
        var rate: Float64 = 0
        var address = property(kAudioDevicePropertyNominalSampleRate)
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr else { return false }
        return rate == expected
    }

    private func property(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private func check(_ status: OSStatus) throws {
        guard status == noErr else {
            if status == kAudioDevicePermissionsError { throw CapturePermission.systemAudio }
            throw PisaError.message(Lfmt("Не удалось подключить системный звук (код %lld). Проверьте доступ Pisa к системному аудио в настройках конфиденциальности macOS и повторите запись", Int64(status)))
        }
    }
}
