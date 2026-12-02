import AVFoundation
import Foundation
import XCTest
@testable import PisaCore

final class AudioDeviceSwitchTests: XCTestCase {
    func testNormalizerConvertsSwitchingDeviceFormatsAndWritesValidCAF() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let cafURL = directory.appendingPathComponent("switch-test-mic.caf")
        let canonical = AudioBufferNormalizer.canonicalFormat
        let writer = try AVAudioFile(
            forWriting: cafURL,
            settings: canonical.settings,
            commonFormat: canonical.commonFormat,
            interleaved: canonical.isInterleaved
        )
        let normalizer = AudioBufferNormalizer(outputFormat: canonical)

        // 1. Built-in mic: 48 kHz mono Float32 (0.5 s)
        let mic48k = try makeFloat32Buffer(sampleRate: 48_000, channels: 1, interleaved: false, seconds: 0.5, frequency: 440)
        // 2. AirPods HFP: 24 kHz mono Int16 (0.5 s in two 0.25 s chunks to verify converter reuse)
        let hfp24kA = try makeInt16Buffer(sampleRate: 24_000, channels: 1, interleaved: true, seconds: 0.25, frequency: 523.25)
        let hfp24kB = try makeInt16Buffer(sampleRate: 24_000, channels: 1, interleaved: true, seconds: 0.25, frequency: 523.25)
        // 3. Bluetooth 16 kHz mono Float32 (0.5 s)
        let bt16k = try makeFloat32Buffer(sampleRate: 16_000, channels: 1, interleaved: false, seconds: 0.5, frequency: 659.25)
        // 4. External USB stereo: 44.1 kHz stereo interleaved Float32 (0.5 s)
        let usb44k = try makeFloat32Buffer(sampleRate: 44_100, channels: 2, interleaved: true, seconds: 0.5, frequency: 783.99)
        // 5. Back to built-in mic: 48 kHz mono Float32 (0.5 s)
        let back48k = try makeFloat32Buffer(sampleRate: 48_000, channels: 1, interleaved: false, seconds: 0.5, frequency: 880)

        let sequence: [(AVAudioPCMBuffer, Bool)] = [
            (mic48k, false),
            (hfp24kA, true),
            (hfp24kB, false),
            (bt16k, true),
            (usb44k, true),
            (back48k, true)
        ]

        for (buffer, shouldResetForNewDevice) in sequence {
            if shouldResetForNewDevice {
                normalizer.reset()
            }
            let normalized = try XCTUnwrap(try normalizer.normalize(buffer))
            XCTAssertEqual(normalized.format.sampleRate, 48_000)
            XCTAssertEqual(normalized.format.channelCount, 1)
            XCTAssertEqual(normalized.format.commonFormat, .pcmFormatFloat32)
            XCTAssertFalse(normalized.format.isInterleaved)
            XCTAssertGreaterThan(normalized.frameLength, 0)

            let samples = try XCTUnwrap(normalized.floatChannelData?[0])
            for index in 0..<Int(normalized.frameLength) {
                XCTAssertTrue(samples[index].isFinite)
            }
            try writer.write(from: normalized)
        }

        if let tail = try normalizer.flush(), tail.frameLength > 0 {
            try writer.write(from: tail)
        }
        writer.close()

        let reader = try AVAudioFile(forReading: cafURL)
        XCTAssertEqual(reader.processingFormat.sampleRate, 48_000)
        XCTAssertEqual(reader.processingFormat.channelCount, 1)
        let totalDuration = Double(reader.length) / reader.processingFormat.sampleRate
        XCTAssertEqual(totalDuration, 2.5, accuracy: 0.02)

        let readBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: AVAudioFrameCount(reader.length)))
        try reader.read(into: readBuffer)
        let readSamples = try XCTUnwrap(readBuffer.floatChannelData?[0])
        var maxMagnitude: Float = 0
        for index in 0..<Int(readBuffer.frameLength) {
            let value = readSamples[index]
            XCTAssertTrue(value.isFinite)
            maxMagnitude = max(maxMagnitude, abs(value))
        }
        XCTAssertGreaterThan(maxMagnitude, 0.05)

        let boundary = CaptureTrackBoundary(url: cafURL, offset: 0, frames: reader.length, sampleRate: reader.processingFormat.sampleRate)
        let windowFiles = try CaptureWindow.copy([boundary], start: 0.25, end: 2.25, directory: directory)
        XCTAssertEqual(windowFiles.count, 1)
        let windowReader = try AVAudioFile(forReading: windowFiles[0].url)
        XCTAssertEqual(windowReader.length, 96_000)
    }

    func testNormalizerHandlesInt32MultiChannelEmptyAndNaNSamples() throws {
        let normalizer = AudioBufferNormalizer()

        // Empty buffer produces nil without error.
        let canonicalFormat = AudioBufferNormalizer.canonicalFormat
        let empty = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: 64))
        empty.frameLength = 0
        XCTAssertNil(try normalizer.normalize(empty))

        // NaN sample in canonical buffer is sanitized to finite output.
        let dirty = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: 128))
        dirty.frameLength = 128
        let dirtyPtr = try XCTUnwrap(dirty.floatChannelData?[0])
        for i in 0..<128 { dirtyPtr[i] = 0.25 }
        dirtyPtr[17] = .nan
        dirtyPtr[42] = .infinity
        let cleaned = try XCTUnwrap(try normalizer.normalize(dirty))
        let cleanedPtr = try XCTUnwrap(cleaned.floatChannelData?[0])
        for i in 0..<128 {
            XCTAssertTrue(cleanedPtr[i].isFinite)
        }
        XCTAssertEqual(cleanedPtr[17], 0)
        XCTAssertEqual(cleanedPtr[42], 0)

        // 96 kHz stereo Int32 -> 48 kHz mono Float32.
        let int32Format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 96_000, channels: 2, interleaved: false))
        let int32Frames: AVAudioFrameCount = 9_600 // 0.1 s
        let int32Buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: int32Format, frameCapacity: int32Frames))
        int32Buffer.frameLength = int32Frames
        let ch0 = try XCTUnwrap(int32Buffer.int32ChannelData?[0])
        let ch1 = try XCTUnwrap(int32Buffer.int32ChannelData?[1])
        for i in 0..<Int(int32Frames) {
            let sample = Int32(sin(2.0 * Double.pi * 440.0 * Double(i) / 96_000.0) * Double(Int32.max / 4))
            ch0[i] = sample
            ch1[i] = sample
        }
        let normalizedInt32 = try XCTUnwrap(try normalizer.normalize(int32Buffer))
        XCTAssertEqual(normalizedInt32.format.sampleRate, 48_000)
        XCTAssertEqual(normalizedInt32.format.channelCount, 1)
        XCTAssertEqual(Double(normalizedInt32.frameLength), 4_800, accuracy: 64)

        // 4-channel interleaved Float32 with discrete channel layout -> 48 kHz mono Float32.
        normalizer.reset()
        let quadLayout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4))
        let quadFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: true, channelLayout: quadLayout)
        let quadBuffer = try makeFloat32Buffer(format: quadFormat, seconds: 0.1, frequency: 330)
        let normalizedQuad = try XCTUnwrap(try normalizer.normalize(quadBuffer))
        XCTAssertEqual(normalizedQuad.format.sampleRate, 48_000)
        XCTAssertEqual(normalizedQuad.format.channelCount, 1)
        XCTAssertEqual(normalizedQuad.frameLength, 4_800)
        let quadSamples = try XCTUnwrap(normalizedQuad.floatChannelData?[0])
        XCTAssertTrue((0..<Int(normalizedQuad.frameLength)).allSatisfy { quadSamples[$0].isFinite })
        XCTAssertGreaterThan((0..<Int(normalizedQuad.frameLength)).map { abs(quadSamples[$0]) }.max() ?? 0, 0.05)
    }

    func testAudioTimelineAllowsAirPodsHandshakeGapAndOverlap() {
        let rate: Double = 48_000
        let first: Double = 1_000.0

        // 1. 5-second Bluetooth AirPods handshake pause fills silence instead of failing.
        let fiveSecondPause = AudioTimeline.action(
            track: .microphone,
            timestamp: first + 6.0,
            firstTimestamp: first,
            hostNow: first + 6.05,
            framesWritten: 48_000, // 1.0 s already written
            bufferFrameCount: 960,
            sampleRate: rate
        )
        XCTAssertEqual(fiveSecondPause, .write(leadingSilenceFrames: 240_000, skipPrefixFrames: 0))

        // 2. 60-second microphone reconnect pause also fills silence cleanly.
        let sixtySecondPause = AudioTimeline.action(
            track: .microphone,
            timestamp: first + 61.0,
            firstTimestamp: first,
            hostNow: first + 61.0,
            framesWritten: 48_000,
            bufferFrameCount: 960,
            sampleRate: rate
        )
        XCTAssertEqual(sixtySecondPause, .write(leadingSilenceFrames: 2_880_000, skipPrefixFrames: 0))

        // 3. > 300-second microphone clock jump is rejected to prevent writing gigabytes of zeros.
        let excessiveJump = AudioTimeline.action(
            track: .microphone,
            timestamp: first + 302.0,
            firstTimestamp: first,
            hostNow: first + 302.0,
            framesWritten: 48_000,
            bufferFrameCount: 960,
            sampleRate: rate
        )
        guard case .reject = excessiveJump else {
            return XCTFail("Expected > 300 s microphone jump to be rejected")
        }

        // 4. Long system audio silence (> 300 s) remains allowed when host clock has elapsed.
        let longSystemSilence = AudioTimeline.action(
            track: .systemAudio,
            timestamp: first + 601.0,
            firstTimestamp: first,
            hostNow: first + 601.0,
            framesWritten: 48_000,
            bufferFrameCount: 960,
            sampleRate: rate
        )
        XCTAssertEqual(longSystemSilence, .write(leadingSilenceFrames: 28_800_000, skipPrefixFrames: 0))

        // 5. -200 ms overlap after AVCaptureSession restart with a short 20 ms buffer is ignored safely.
        let fullyOverlapped = AudioTimeline.action(
            track: .microphone,
            timestamp: first + 0.8,
            firstTimestamp: first,
            hostNow: first + 1.0,
            framesWritten: 48_000, // 1.0 s written; -0.2 s = -9,600 frames
            bufferFrameCount: 960,
            sampleRate: rate
        )
        XCTAssertEqual(fullyOverlapped, .ignore)

        // 6. -200 ms overlap on a 500 ms buffer trims the overlapping 200 ms prefix (9,600 frames).
        let partiallyOverlapped = AudioTimeline.action(
            track: .microphone,
            timestamp: first + 0.8,
            firstTimestamp: first,
            hostNow: first + 1.3,
            framesWritten: 48_000,
            bufferFrameCount: 24_000,
            sampleRate: rate
        )
        XCTAssertEqual(partiallyOverlapped, .write(leadingSilenceFrames: 0, skipPrefixFrames: 9_600))

        // 7. Backward clock jump beyond 5 seconds is rejected.
        let excessiveBackward = AudioTimeline.action(
            track: .microphone,
            timestamp: first + 4.0,
            firstTimestamp: first,
            hostNow: first + 10.0,
            framesWritten: 480_000, // 10.0 s written; -6.0 s jump
            bufferFrameCount: 960,
            sampleRate: rate
        )
        guard case .reject = excessiveBackward else {
            return XCTFail("Expected < -5 s microphone overlap to be rejected")
        }

        // 8. Future timestamp > hostNow + 5 s is rejected.
        let futureTimestamp = AudioTimeline.action(
            track: .microphone,
            timestamp: first + 20.0,
            firstTimestamp: first,
            hostNow: first + 1.0,
            framesWritten: 48_000,
            bufferFrameCount: 960,
            sampleRate: rate
        )
        guard case .reject = futureTimestamp else {
            return XCTFail("Expected future timestamp to be rejected")
        }

        // 9. Non-finite timestamp is rejected.
        let nanTimestamp = AudioTimeline.action(
            track: .microphone,
            timestamp: .nan,
            firstTimestamp: first,
            hostNow: first + 1.0,
            framesWritten: 0,
            bufferFrameCount: 960,
            sampleRate: rate
        )
        guard case .reject = nanTimestamp else {
            return XCTFail("Expected NaN timestamp to be rejected")
        }

        // 10. Sub-10ms clock jitter does not insert or trim frames.
        let sub10msJitter = AudioTimeline.action(
            track: .microphone,
            timestamp: first + 1.004,
            firstTimestamp: first,
            hostNow: first + 1.004,
            framesWritten: 48_000,
            bufferFrameCount: 960,
            sampleRate: rate
        )
        XCTAssertEqual(sub10msJitter, .write(leadingSilenceFrames: 0, skipPrefixFrames: 0))
    }

    private func makeFloat32Buffer(
        sampleRate: Double,
        channels: AVAudioChannelCount,
        interleaved: Bool,
        seconds: Double,
        frequency: Double
    ) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: channels, interleaved: interleaved)
        )
        return try makeFloat32Buffer(format: format, seconds: seconds, frequency: frequency)
    }

    private func makeFloat32Buffer(
        format: AVAudioFormat,
        seconds: Double,
        frequency: Double
    ) throws -> AVAudioPCMBuffer {
        let frames = Int((seconds * format.sampleRate).rounded())
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let channels = Int(format.channelCount)
        if format.isInterleaved {
            let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let raw = try XCTUnwrap(list.first?.mData).assumingMemoryBound(to: Float.self)
            for frame in 0..<frames {
                let value = Float(0.25 * sin(2.0 * Double.pi * frequency * Double(frame) / format.sampleRate))
                for ch in 0..<channels {
                    raw[frame * channels + ch] = value
                }
            }
        } else {
            let channelData = try XCTUnwrap(buffer.floatChannelData)
            for frame in 0..<frames {
                let value = Float(0.25 * sin(2.0 * Double.pi * frequency * Double(frame) / format.sampleRate))
                for ch in 0..<channels {
                    channelData[ch][frame] = value
                }
            }
        }
        return buffer
    }

    private func makeInt16Buffer(
        sampleRate: Double,
        channels: AVAudioChannelCount,
        interleaved: Bool,
        seconds: Double,
        frequency: Double
    ) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: channels, interleaved: interleaved)
        )
        let frames = Int((seconds * sampleRate).rounded())
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let count = Int(channels)
        if interleaved {
            let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let raw = try XCTUnwrap(list.first?.mData).assumingMemoryBound(to: Int16.self)
            for frame in 0..<frames {
                let value = Int16(0.25 * Double(Int16.max) * sin(2.0 * Double.pi * frequency * Double(frame) / sampleRate))
                for ch in 0..<count {
                    raw[frame * count + ch] = value
                }
            }
        } else {
            let channelData = try XCTUnwrap(buffer.int16ChannelData)
            for frame in 0..<frames {
                let value = Int16(0.25 * Double(Int16.max) * sin(2.0 * Double.pi * frequency * Double(frame) / sampleRate))
                for ch in 0..<count {
                    channelData[ch][frame] = value
                }
            }
        }
        return buffer
    }
}
