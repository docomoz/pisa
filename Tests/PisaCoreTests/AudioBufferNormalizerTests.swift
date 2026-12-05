import AVFoundation
import Foundation
import XCTest
@testable import PisaCore

final class AudioBufferNormalizerTests: XCTestCase {
    private final class StridedPCMBuffer: AVAudioPCMBuffer {
        private let customStride: Int

        init?(pcmFormat format: AVAudioFormat, frameCount: AVAudioFrameCount, stride: Int) {
            self.customStride = stride
            super.init(pcmFormat: format, frameCapacity: frameCount * AVAudioFrameCount(max(1, stride)))
            self.frameLength = frameCount
        }

        override var stride: Int { customStride }
    }

    func testStrideChangeWithMatchingFormatRebuildsConverterAndPreservesSamples() throws {
        let format = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)
        )
        let normalizer = AudioBufferNormalizer()
        let framesPerChunk = 2_400

        let first = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(framesPerChunk)))
        first.frameLength = AVAudioFrameCount(framesPerChunk)
        let firstPtr = try XCTUnwrap(first.floatChannelData?[0])
        for index in 0..<framesPerChunk {
            firstPtr[index] = Float(0.25 * sin(2.0 * Double.pi * 440.0 * Double(index) / 24_000.0))
        }

        let second = try XCTUnwrap(StridedPCMBuffer(pcmFormat: format, frameCount: AVAudioFrameCount(framesPerChunk), stride: 2))
        let secondPtr = try XCTUnwrap(second.floatChannelData?[0])
        for index in 0..<framesPerChunk {
            secondPtr[index * 2] = Float(0.25 * sin(2.0 * Double.pi * 440.0 * Double(framesPerChunk + index) / 24_000.0))
            secondPtr[index * 2 + 1] = 0.95
        }

        let third = try XCTUnwrap(StridedPCMBuffer(pcmFormat: format, frameCount: AVAudioFrameCount(framesPerChunk), stride: 2))
        let thirdPtr = try XCTUnwrap(third.floatChannelData?[0])
        for index in 0..<framesPerChunk {
            thirdPtr[index * 2] = Float(0.25 * sin(2.0 * Double.pi * 440.0 * Double(framesPerChunk * 2 + index) / 24_000.0))
            thirdPtr[index * 2 + 1] = -0.95
        }

        var collected: [Float] = []
        for buffer in [first, second, third] {
            if let normalized = try normalizer.normalize(buffer) {
                let ptr = try XCTUnwrap(normalized.floatChannelData?[0])
                collected.append(contentsOf: UnsafeBufferPointer(start: ptr, count: Int(normalized.frameLength)))
            }
        }
        if let tail = try normalizer.flush() {
            let ptr = try XCTUnwrap(tail.floatChannelData?[0])
            collected.append(contentsOf: UnsafeBufferPointer(start: ptr, count: Int(tail.frameLength)))
        }

        XCTAssertEqual(Double(collected.count), 14_400, accuracy: 128)
        XCTAssertTrue(collected.allSatisfy(\.isFinite))
        let maxAbs = collected.map { abs($0) }.max() ?? 0
        XCTAssertLessThan(maxAbs, 0.35)

        let secondHalf = Array(collected.dropFirst(collected.count / 2))
        let rms = sqrt(secondHalf.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(secondHalf.count))
        XCTAssertEqual(rms, 0.25 / sqrt(2.0), accuracy: 0.03)
    }

    func testFlushReturnsResamplerTailAfter16kAnd24kTo48k() throws {
        for sampleRate in [16_000.0, 24_000.0] {
            let format = try XCTUnwrap(
                AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
            )
            let normalizer = AudioBufferNormalizer()
            let chunkFrames = Int((0.02 * sampleRate).rounded())
            let chunkCount = 10
            var normalizedFrames = 0

            for chunkIndex in 0..<chunkCount {
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)))
                buffer.frameLength = AVAudioFrameCount(chunkFrames)
                let ptr = try XCTUnwrap(buffer.floatChannelData?[0])
                for frame in 0..<chunkFrames {
                    let sampleIndex = chunkIndex * chunkFrames + frame
                    ptr[frame] = Float(0.25 * sin(2.0 * Double.pi * 440.0 * Double(sampleIndex) / sampleRate))
                }
                if let normalized = try normalizer.normalize(buffer) {
                    XCTAssertEqual(normalized.format.sampleRate, 48_000)
                    XCTAssertEqual(normalized.format.channelCount, 1)
                    normalizedFrames += Int(normalized.frameLength)
                }
            }

            let tail = try XCTUnwrap(try normalizer.flush())
            XCTAssertGreaterThan(tail.frameLength, 0)
            XCTAssertEqual(tail.format.sampleRate, 48_000)
            XCTAssertEqual(tail.format.channelCount, 1)
            let tailPtr = try XCTUnwrap(tail.floatChannelData?[0])
            for index in 0..<Int(tail.frameLength) {
                XCTAssertTrue(tailPtr[index].isFinite)
            }

            let totalFrames = normalizedFrames + Int(tail.frameLength)
            XCTAssertEqual(Double(totalFrames), 9_600, accuracy: 160)
            XCTAssertNil(try normalizer.flush())
        }
    }
}
