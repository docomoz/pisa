import Foundation
import AVFoundation
import Darwin

/// WebRTC AEC3 receives synchronized system playback as its explicit reference.
/// Runs before ASR; originals are never overwritten. Memory is bounded for long calls.
final class AcousticEcho {
    private let processor: OpaquePointer
    static let frameSize = 320 // Two 10 ms WebRTC frames at 16 kHz.
    static let latency = 128 // AEC3 framing, measured by near-only correlation.
    init() throws {
        guard let processor = PisyaEchoCreate() else { throw PisaError.message("Не удалось подготовить подавление эха") }
        self.processor = processor
    }
    deinit { PisyaEchoDestroy(processor) }
    func process(microphone: [Float], reference: [Float]) throws -> [Float] {
        precondition(microphone.count == Self.frameSize && reference.count == Self.frameSize)
        var output = [Float](repeating: 0, count: Self.frameSize)
        try process(microphone: microphone, reference: reference, into: &output)
        return output
    }
    func process(microphone: [Float], reference: [Float], into output: inout [Float]) throws {
        precondition(microphone.count == Self.frameSize && reference.count == Self.frameSize && output.count == Self.frameSize)
        try microphone.withUnsafeBufferPointer { mic in try reference.withUnsafeBufferPointer { ref in try output.withUnsafeMutableBufferPointer { out in
            for start in stride(from: 0, to: Self.frameSize, by: 160) {
                if PisyaEchoProcess(processor, mic.baseAddress! + start, ref.baseAddress! + start, out.baseAddress! + start) != 0 {
                    throw PisaError.message("Не удалось обработать микрофон: эхоподавление недоступно")
                }
            }
        } } }
    }
    static func outputStartFrame(offset: Double, start: Double) -> Int64 {
        max(0, Int64(ceil((start - offset) * 16_000)))
    }

    static func clean(microphone: URL, offset: Double, reference: URL, referenceOffset: Double, outputStart: Double? = nil,
                      outputDirectory: URL? = nil, progress: @escaping @Sendable (Double, String) async -> Void) async throws -> URL {
        let files = FileManager.default
        let result = (outputDirectory?.appendingPathComponent(microphone.lastPathComponent) ?? microphone)
            .deletingPathExtension().appendingPathExtension("clean." + UUID().uuidString + ".caf")
        let stagingName = ".pisa-aec-" + UUID().uuidString
        let stagingDirectory = result.deletingLastPathComponent().appendingPathComponent(stagingName, isDirectory: true)
        let temporary: URL
        do {
            try files.createDirectory(at: stagingDirectory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            temporary = stagingDirectory
        } catch {
            temporary = files.temporaryDirectory.appendingPathComponent(stagingName, isDirectory: true)
            try files.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        defer { try? files.removeItem(at: temporary) }
        let micReader = try PreparedTrackReader(url: microphone)
        let refReader = try PreparedTrackReader(url: reference)
        let micLength = Int64(micReader.sampleCount)
        let staged = temporary.appendingPathComponent("clean.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let writer = try AVAudioFile(forWriting: staged, settings: format.settings)
        let firstOutput = Self.outputStartFrame(offset: offset, start: outputStart ?? offset)
        var alignment = try await EchoAlignment.estimate(microphone: micReader, reference: refReader, offset: offset, referenceOffset: referenceOffset) { fraction, phase in
            await progress(fraction * 0.25, phase)
        }
        // An extended live window may have useful echo only near its end.
        // Try adjacent probes when the coarse search found no stable delay.
        if firstOutput > 0, micLength > 30 * 16_000, alignment.points.isEmpty {
            alignment = try await EchoAlignment.estimate(microphone: micReader, reference: refReader, offset: offset,
                referenceOffset: referenceOffset, denseProbes: true) { _, _ in }
        }
        let processor = try AcousticEcho()
        var position: Int64 = 0
        // Offline lookahead keeps small negative clock offsets causal for the adaptive filter.
        func referencePosition(_ position: Int64, delay: Double) -> Int64 {
            EchoAlignment.referencePosition(microphonePosition: position, offset: offset, referenceOffset: referenceOffset, delay: delay)
        }
        var delay = alignment.delay(at: 0)
        // Reusable buffers eliminate hundreds of thousands of small heap and
        // AVAudioPCMBuffer allocations during long meetings.
        var inputFrame = [Float](repeating: 0, count: frameSize)
        var playbackFrame = [Float](repeating: 0, count: frameSize)
        var outputFrame = [Float](repeating: 0, count: frameSize)
        let zeroFrame = [Float](repeating: 0, count: frameSize)
        // Offline calibration learns the room before the first word is emitted.
        // Clear capture history, then prime the render lookahead from the actual
        // preceding reference. Zeroing both histories loses the first echo's
        // reference and creates a false near-end transient at the file boundary.
        let calibration = min(micLength, 16000 * 5)
        let cancellationInterval = Int64(frameSize * 64)
        var training: Int64 = 0
        while training < calibration {
            if training % cancellationInterval == 0 { try Task.checkCancellation() }
            micReader.copySamples(at: training, count: frameSize, into: &inputFrame)
            refReader.copySamples(at: referencePosition(training, delay: delay), count: frameSize, into: &playbackFrame)
            try processor.process(microphone: inputFrame, reference: playbackFrame, into: &outputFrame)
            training += Int64(frameSize)
        }
        for warmup in stride(from: Int64(-16000), to: 0, by: frameSize) {
            refReader.copySamples(at: referencePosition(warmup, delay: delay), count: frameSize, into: &playbackFrame)
            try processor.process(microphone: zeroFrame, reference: playbackFrame, into: &outputFrame)
        }
        let writeCapacity = Int(PreparedTrackReader.chunkFrames)
        guard let writeBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(writeCapacity)) else {
            throw PisaError.message("Не удалось выделить буфер записи эхоподавления")
        }
        let writeChannel = writeBuffer.floatChannelData![0]
        var bufferedFrames = 0
        func flushWriteBuffer() throws {
            guard bufferedFrames > 0 else { return }
            writeBuffer.frameLength = AVAudioFrameCount(bufferedFrames)
            try writer.write(from: writeBuffer)
            bufferedFrames = 0
        }
        while position < micLength + Int64(latency) {
            if position % cancellationInterval == 0 { try Task.checkCancellation() }
            // Playback is submitted 100 ms before its expected microphone echo;
            // change its mapping at that future mic time, not 100 ms too late.
            let nextDelay = alignment.delay(at: Double(position) / 16000 + 0.1)
            if abs(nextDelay - delay) > 0.02 {
                delay = nextDelay
                // Keep the learned room filter and near-end state. Recreating AEC
                // here would train on (and suppress) a quiet boundary utterance.

            }
            micReader.copySamples(at: position, count: frameSize, into: &inputFrame)
            refReader.copySamples(at: referencePosition(position, delay: delay), count: frameSize, into: &playbackFrame)
            try processor.process(microphone: inputFrame, reference: playbackFrame, into: &outputFrame)
            let outputPosition = position - Int64(latency)
            let leadingSkip = Int(max(0, firstOutput - outputPosition))
            let writePosition = max(firstOutput, outputPosition)
            if leadingSkip < frameSize && writePosition < micLength {
                let count = Int(min(Int64(frameSize - leadingSkip), micLength - writePosition))
                if bufferedFrames + count > writeCapacity {
                    try flushWriteBuffer()
                }
                outputFrame.withUnsafeBufferPointer {
                    writeChannel.advanced(by: bufferedFrames).update(from: $0.baseAddress! + leadingSkip, count: count)
                }
                bufferedFrames += count
            }
            position += Int64(frameSize)
            if position % 16000 == 0 { await progress(0.25 + min(1, Double(position) / Double(max(1, micLength))) * 0.75, "Подавляю эхо · \(timecode(Double(position) / 16000))") }
        }
        try flushWriteBuffer()
        writer.close()
        try Task.checkCancellation()
        // A successful, complete file replaces the previous derivative in one rename.
        if temporary != stagingDirectory {
            // FileManager can copy across volumes. Require rename semantics even
            // from the fallback so an incomplete derivative can never be visible.
            if rename(staged.path, result.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else if files.fileExists(atPath: result.path) {
            _ = try files.replaceItemAt(result, withItemAt: staged)
        } else {
            try files.moveItem(at: staged, to: result)
        }
        return result
    }
    static func frame(_ file: AVAudioFile, at position: Int64, count: Int) throws -> [Float] {
        var result = [Float](repeating: 0, count: count)
        let leading = Int(min(Int64(count), max(0, -position)))
        let start = max(0, position)
        var read = 0
        while leading + read < count && start + Int64(read) < file.length {
            file.framePosition = start + Int64(read)
            let n = AVAudioFrameCount(min(Int64(count - leading - read), file.length - file.framePosition))
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n)!
            try file.read(into: buffer, frameCount: n)
            guard buffer.frameLength > 0 else { break }
            let fetched = Int(buffer.frameLength)
            result.withUnsafeMutableBufferPointer { dst in
                dst.baseAddress!.advanced(by: leading + read).update(from: buffer.floatChannelData![0], count: fetched)
            }
            read += fetched
        }
        return result
    }
}
