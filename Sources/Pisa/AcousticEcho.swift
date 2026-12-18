import Accelerate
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
        guard let processor = PisyaEchoCreate() else { throw PisaError.message(L("Не удалось подготовить подавление эха")) }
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
                    throw PisaError.message(L("Не удалось обработать микрофон: эхоподавление недоступно"))
                }
            }
        } } }
    }
    static func outputStartFrame(offset: Double, start: Double) -> Int64 {
        max(0, Int64(ceil((start - offset) * 16_000)))
    }

    static func clean(microphone: URL, offset: Double, reference: URL, referenceOffset: Double, outputStart: Double? = nil,
                      outputDirectory: URL? = nil, microphoneReader: PreparedTrackReader? = nil,
                      referenceReader: PreparedTrackReader? = nil,
                      progress: @escaping @Sendable (Double, String) async -> Void) async throws -> URL {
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
        let micReader = try microphoneReader ?? PreparedTrackReader(url: microphone)
        let refReader = try referenceReader ?? PreparedTrackReader(url: reference)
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
        // Offline lookahead keeps small negative clock offsets causal for the adaptive filter.
        func referencePosition(_ position: Int64, delay: Double, margin: Double = 0.1) -> Int64 {
            EchoAlignment.referencePosition(microphonePosition: position, offset: offset, referenceOffset: referenceOffset, delay: delay, margin: margin)
        }
        let initialDelay = alignment.delay(at: 0)
        // Reusable buffers eliminate hundreds of thousands of small heap and
        // AVAudioPCMBuffer allocations during long meetings.
        var inputFrame = [Float](repeating: 0, count: frameSize)
        var playbackFrame = [Float](repeating: 0, count: frameSize)
        var outputFrame = [Float](repeating: 0, count: frameSize)
        var outgoingFrame = [Float](repeating: 0, count: frameSize)
        let zeroFrame = [Float](repeating: 0, count: frameSize)
        let delayChangeThreshold = 0.02
        var calibration = min(micLength, 16_000 * 5)
        if let firstChange = alignment.points.first(where: { abs($0.delay - initialDelay) > delayChangeThreshold }) {
            let completeFrames = Int64(firstChange.time * 16_000 / Double(frameSize))
            calibration = min(calibration, completeFrames * Int64(frameSize))
        }
        let cancellationInterval = Int64(frameSize * 64)
        func preparedProcessor(at position: Int64, delay: Double) throws -> AcousticEcho {
            try Task.checkCancellation()
            let processor = try AcousticEcho()
            // Learn the room with the opening alignment, even when rejoining
            // later in the file. The capture around the jump may be double-talk.
            for training in stride(from: Int64(0), to: calibration, by: frameSize) {
                if training % cancellationInterval == 0 { try Task.checkCancellation() }
                micReader.copySamples(at: training, count: frameSize, into: &inputFrame)
                refReader.copySamples(at: referencePosition(training, delay: initialDelay), count: frameSize, into: &playbackFrame)
                try processor.process(microphone: inputFrame, reference: playbackFrame, into: &outputFrame)
            }
            // Fill the render history for the new alignment and clear the old
            // capture history before any samples from this position are emitted.
            for warmup in stride(from: position - 16_000, to: position, by: frameSize) {
                refReader.copySamples(at: referencePosition(warmup, delay: delay), count: frameSize, into: &playbackFrame)
                try processor.process(microphone: zeroFrame, reference: playbackFrame, into: &outputFrame)
            }
            return processor
        }
        var position: Int64 = 0
        var delay = initialDelay
        var processor = try preparedProcessor(at: position, delay: delay)
        let recalibrationLimit = 3
        var remainingRecalibrations = recalibrationLimit
        let jumpPositions = alignment.points.dropFirst().prefix(recalibrationLimit).map { Int64(($0.time * 16_000).rounded()) }
        let jumpGuard = try jumpPositions.isEmpty ? nil : ClockJumpEchoGuard(
            microphone: micReader, reference: refReader, calibration: Int(calibration),
            referenceStart: referencePosition(0, delay: initialDelay, margin: 0)
        )
        let writeCapacity = Int(PreparedTrackReader.chunkFrames)
        guard let writeBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(writeCapacity)) else {
            throw PisaError.message(L("Не удалось выделить буфер записи эхоподавления"))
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
            // A fresh processor already has the new render lookahead, so switch
            // at capture time. After the budget, update the continuous processor
            // 100 ms earlier to account for its render-to-capture delay.
            let lookahead = remainingRecalibrations > 0 ? 0.0 : 0.1
            let nextDelay = alignment.delay(at: Double(position) / 16_000 + lookahead)
            let previousDelay = delay
            var outgoingProcessor: AcousticEcho?
            if abs(nextDelay - delay) > delayChangeThreshold {
                if remainingRecalibrations > 0 {
                    let replacement = try preparedProcessor(at: position, delay: nextDelay)
                    outgoingProcessor = processor
                    processor = replacement
                    remainingRecalibrations -= 1
                }
                delay = nextDelay
            }
            micReader.copySamples(at: position, count: frameSize, into: &inputFrame)
            refReader.copySamples(at: referencePosition(position, delay: delay), count: frameSize, into: &playbackFrame)
            try processor.process(microphone: inputFrame, reference: playbackFrame, into: &outputFrame)
            if let outgoingProcessor {
                refReader.copySamples(at: referencePosition(position, delay: previousDelay), count: frameSize, into: &playbackFrame)
                try outgoingProcessor.process(microphone: inputFrame, reference: playbackFrame, into: &outgoingFrame)
                // The replacement has no capture samples for the first 128
                // outputs. Keep that part from the outgoing filter and blend
                // the rest of the frame on the same microphone timeline.
                for i in 0..<frameSize {
                    let blend = Float(max(0, i - latency)) / Float(frameSize - latency - 1)
                    outputFrame[i] = outgoingFrame[i] * (1 - blend) + outputFrame[i] * blend
                }
            }
            let outputPosition = position - Int64(latency)
            if let jumpGuard, let jump = jumpPositions.min(by: { abs($0 - outputPosition) < abs($1 - outputPosition) }),
               abs(jump - outputPosition) < ClockJumpEchoGuard.radius {
                let outputDelay = alignment.delay(at: Double(outputPosition) / 16_000)
                jumpGuard.protect(&outputFrame, at: outputPosition, jump: jump,
                    referencePosition: referencePosition(outputPosition, delay: outputDelay, margin: 0))
            }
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
            if position % 16000 == 0 { await progress(0.25 + min(1, Double(position) / Double(max(1, micLength))) * 0.75, Lfmt("Подавляю эхо · %@", timecode(Double(position) / 16000))) }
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

/// A fixed room filter can preserve quiet double-talk when AEC3's nonlinear
/// suppressor mistakes it for residual echo. Use it around clock jumps only
/// when it explains the held-out calibration and the current microphone frame.
private final class ClockJumpEchoGuard {
    static let radius: Int64 = 2 * 16_000
    private static let tapCount = 1024
    // Include a few milliseconds of lookahead to tolerate small lag errors.
    private static let referenceLead = 128
    private let microphone: PreparedTrackReader
    private let reference: PreparedTrackReader
    private let coefficients: [Float]
    private var capture = [Float](repeating: 0, count: AcousticEcho.frameSize)
    private var render = [Float](repeating: 0, count: AcousticEcho.frameSize + ClockJumpEchoGuard.tapCount - 1)
    private var residual = [Float](repeating: 0, count: AcousticEcho.frameSize)

    init?(microphone: PreparedTrackReader, reference: PreparedTrackReader, calibration: Int, referenceStart: Int64) throws {
        guard calibration >= 16_000 else { return nil }
        let heldOutCount = min(16_000, calibration / 3)
        let trainingCount = calibration - heldOutCount
        let capture = microphone.samples(at: 0, count: calibration)
        let render = reference.samples(at: referenceStart + Int64(Self.referenceLead - Self.tapCount + 1),
            count: calibration + Self.tapCount - 1)
        var coefficients = [Float](repeating: 0, count: Self.tapCount)
        let taps = vDSP_Length(Self.tapCount)
        let validated = try render.withUnsafeBufferPointer { referenceSamples in
            try coefficients.withUnsafeMutableBufferPointer { weights in
                let reference = referenceSamples.baseAddress!
                let weights = weights.baseAddress!
                var renderPower: Float = 0
                for i in 0..<trainingCount {
                    let input = reference + i
                    if i.isMultiple(of: 4096) {
                        try Task.checkCancellation()
                        vDSP_svesq(input, 1, &renderPower, taps)
                    }
                    if renderPower > 1e-4 {
                        var prediction: Float = 0
                        vDSP_dotpr(input, 1, weights, 1, &prediction, taps)
                        var update = 0.6 * (capture[i] - prediction) / renderPower
                        vDSP_vsma(input, 1, &update, weights, 1, weights, 1, taps)
                    }
                    let entering = input[Self.tapCount]
                    let leaving = input[0]
                    renderPower += entering * entering - leaving * leaving
                }
                var capturePower: Float = 0
                var residualPower: Float = 0
                for i in trainingCount..<calibration {
                    var prediction: Float = 0
                    vDSP_dotpr(reference + i, 1, weights, 1, &prediction, taps)
                    let error = capture[i] - prediction
                    residualPower += error * error
                    capturePower += capture[i] * capture[i]
                }
                // Require about 18 dB on samples excluded from training.
                return capturePower > 1e-6 && residualPower < 0.016 * capturePower
            }
        }
        guard validated else { return nil }
        self.microphone = microphone
        self.reference = reference
        self.coefficients = coefficients
    }

    func protect(_ output: inout [Float], at position: Int64, jump: Int64, referencePosition: Int64) {
        microphone.copySamples(at: position, count: capture.count, into: &capture)
        reference.copySamples(at: referencePosition + Int64(Self.referenceLead - Self.tapCount + 1),
            count: render.count, into: &render)
        var capturePower: Float = 0
        var residualPower: Float = 0
        render.withUnsafeBufferPointer { render in
            coefficients.withUnsafeBufferPointer { weights in
                for i in output.indices {
                    var prediction: Float = 0
                    vDSP_dotpr(render.baseAddress! + i, 1, weights.baseAddress!, 1, &prediction, vDSP_Length(Self.tapCount))
                    let error = capture[i] - prediction
                    residual[i] = error
                    capturePower += capture[i] * capture[i]
                    residualPower += error * error
                }
            }
        }
        let maximumResidualRatio: Float = 0.32
        guard capturePower > 1e-6, residualPower < maximumResidualRatio * capturePower else { return }
        let confidence = min(1, (maximumResidualRatio - residualPower / capturePower) / 0.20)
        for i in output.indices {
            let distance = abs(position + Int64(i) - jump)
            let edge = min(1, Float(max(0, Self.radius - distance)) / 1600)
            let blend = confidence * edge
            output[i] += blend * (residual[i] - output[i])
        }
    }
}
