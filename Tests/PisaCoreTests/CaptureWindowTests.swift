import AVFoundation
import Foundation
import XCTest
@testable import PisaCore

final class CaptureWindowTests: XCTestCase {
    func testGrowingCAFSnapshotsPreservePublishedFramesOffsetsAndCleanFailedCopies() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("test-mic.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let writer = try AVAudioFile(forWriting: source, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000))
        buffer.frameLength = 24_000
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<24_000 { channel[i] = Float(i) / 24_000 }
        try writer.write(from: buffer)
        let boundary = CaptureTrackBoundary(url: source, offset: 0, frames: writer.length, sampleRate: 24_000)
        // Snapshot must be limited to the published boundary even as more frames are appended.
        try writer.write(from: buffer)

        let chunks = try CaptureWindow.copy([boundary], start: 0.5, end: 1.5, directory: directory)
        XCTAssertEqual(chunks.count, 1)
        XCTAssertEqual(chunks[0].offset, 0.5)
        XCTAssertEqual(chunks[0].original, source)

        let reader = try AVAudioFile(forReading: chunks[0].url)
        XCTAssertEqual(reader.length, 12_000)
        let result = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 12_000))
        try reader.read(into: result)
        let resultSamples = try XCTUnwrap(result.floatChannelData?[0])
        XCTAssertEqual(resultSamples[0], 0.5, accuracy: 0.0001)
        XCTAssertEqual(resultSamples[11_999], Float(23_999) / 24_000, accuracy: 0.0001)

        let missing = CaptureTrackBoundary(url: directory.appendingPathComponent("missing-remote.caf"),
                                           offset: 0, frames: 24_000, sampleRate: 24_000)
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        XCTAssertThrowsError(try CaptureWindow.copy([boundary, missing], start: 0, end: 1, directory: directory),
                             "A failed track must fail the entire snapshot")
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        XCTAssertEqual(before, after)
        writer.close()

        let intSource = directory.appendingPathComponent("integer-remote.caf")
        let intFormat = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                                    channels: 1, interleaved: true))
        let intWriter = try AVAudioFile(forWriting: intSource, settings: intFormat.settings,
                                          commonFormat: .pcmFormatInt16, interleaved: true)
        let intBuffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: intFormat, frameCapacity: 48_000))
        intBuffer.frameLength = 48_000
        let int16Channel = try XCTUnwrap(intBuffer.int16ChannelData?[0])
        for index in 0..<48_000 { int16Channel[index] = 8192 }
        try intWriter.write(from: intBuffer)
        let intBoundary = CaptureTrackBoundary(url: intSource, offset: 0.25, frames: intWriter.length, sampleRate: 48_000)

        let intFiles = try CaptureWindow.copy([intBoundary], start: 0.5, end: 1, directory: directory)
        XCTAssertEqual(intFiles.count, 1)
        XCTAssertEqual(intFiles[0].offset, 0.5)
        XCTAssertEqual(intFiles[0].original, intSource)
        let intReader = try AVAudioFile(forReading: intFiles[0].url)
        XCTAssertEqual(intReader.length, 24_000)

        let live = try CaptureWindow.live([boundary, intBoundary], start: 0.5, end: 1, directory: directory)
        XCTAssertEqual(live.files.map(\.offset), [0.5, 0.5])
        XCTAssertEqual(live.echoHistory.map(\.offset), [0, 0.25])
        for (index, track) in [boundary, intBoundary].enumerated() {
            let input = try AVAudioFile(forReading: live.files[index].url)
            XCTAssertEqual(input.length, Int64(0.5 * track.sampleRate))
        }

        let single = try CaptureWindow.live([intBoundary], start: 0.5, end: 1, directory: directory)
        XCTAssertTrue(single.echoHistory.isEmpty)
        XCTAssertEqual(single.files.count, 1)

        let delayed = CaptureTrackBoundary(url: intSource, offset: 0.750003, frames: intWriter.length, sampleRate: 48_000)
        let committed = 0.500010
        let offsetWindow = try CaptureWindow.live([boundary, delayed], start: committed, end: 1, directory: directory)
        XCTAssertEqual(offsetWindow.files.map(\.original), [source, intSource])
        XCTAssertEqual(offsetWindow.files[0].offset, 12_001.0 / 24_000)
        XCTAssertGreaterThanOrEqual(offsetWindow.files[0].offset, committed)
        XCTAssertEqual(offsetWindow.files[1].offset, delayed.offset)
        XCTAssertEqual(offsetWindow.echoHistory.map(\.offset), [0, delayed.offset])

        let intResult = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: intReader.processingFormat, frameCapacity: 24_000))
        try intReader.read(into: intResult)
        let intResultSamples = try XCTUnwrap(intResult.floatChannelData?[0])
        XCTAssertEqual(intResultSamples[0], 0.25, accuracy: 0.0001)
        intWriter.close()
    }
}
