import AVFoundation
import Darwin
import Foundation

/// Single-pass 16 kHz mono Float32 PCM cache backed by a read-only memory-mapped
/// temporary file. Avoids repeated AVAudioFile opens, seeks and resampling across
/// AEC alignment, VAD, diarization and contextual verification while keeping
/// dirty memory (phys_footprint) near zero on long meetings.
final class PreparedTrackReader: @unchecked Sendable {
    static let sampleRate: Double = 16_000
    static let chunkFrames: AVAudioFrameCount = 262_144

    let sampleCount: Int
    var duration: Double { Double(sampleCount) / Self.sampleRate }

    private let tempURL: URL?
    private let fd: Int32
    private let mappedBase: UnsafeRawPointer?
    private let mappedBytes: Int

    init(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let sourceFormat = file.processingFormat
        let rawURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pisa-pcm-" + UUID().uuidString + ".f32")
        let writeFD = open(rawURL.path, O_RDWR | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR)
        guard writeFD >= 0 else {
            throw PisaError.message(L("Не удалось подготовить временный буфер аудио"))
        }
        var succeeded = false
        defer {
            if !succeeded {
                close(writeFD)
                try? FileManager.default.removeItem(at: rawURL)
            }
        }
        var totalSamples = 0
        let isAlreadyNormalized = sourceFormat.sampleRate == Self.sampleRate
            && sourceFormat.channelCount == 1
            && sourceFormat.commonFormat == .pcmFormatFloat32
            && !sourceFormat.isInterleaved

        if isAlreadyNormalized {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: Self.chunkFrames) else {
                throw PisaError.message(L("Не удалось выделить буфер чтения аудио"))
            }
            while file.framePosition < file.length {
                try Task.checkCancellation()
                let remaining = file.length - file.framePosition
                let toRead = AVAudioFrameCount(min(Int64(Self.chunkFrames), remaining))
                buffer.frameLength = 0
                try file.read(into: buffer, frameCount: toRead)
                guard buffer.frameLength > 0 else { break }
                let count = Int(buffer.frameLength)
                try Self.writeAll(fd: writeFD, pointer: buffer.floatChannelData![0], byteCount: count * MemoryLayout<Float>.stride)
                totalSamples += count
            }
        } else {
            guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: sourceFormat, to: target),
                  let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: Self.chunkFrames) else {
                throw PisaError.message(L("Не удалось прочитать формат аудио"))
            }
            var inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: Self.chunkFrames)
            while file.framePosition < file.length {
                try Task.checkCancellation()
                output.frameLength = 0
                var conversionError: NSError?
                var readError: Error?
                let status = converter.convert(to: output, error: &conversionError) { requested, inputStatus in
                    guard file.framePosition < file.length else {
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                    do {
                        let count = AVAudioFrameCount(min(Int64(requested), file.length - file.framePosition))
                        if inputBuffer == nil || inputBuffer!.frameCapacity < count {
                            inputBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: max(count, Self.chunkFrames))
                        }
                        guard let input = inputBuffer else {
                            inputStatus.pointee = .endOfStream
                            return nil
                        }
                        input.frameLength = 0
                        try file.read(into: input, frameCount: count)
                        inputStatus.pointee = input.frameLength > 0 ? .haveData : .endOfStream
                        return input
                    } catch {
                        readError = error
                        inputStatus.pointee = .endOfStream
                        return nil
                    }
                }
                if let readError { throw readError }
                if let conversionError { throw conversionError }
                if output.frameLength > 0 {
                    let count = Int(output.frameLength)
                    try Self.writeAll(fd: writeFD, pointer: output.floatChannelData![0], byteCount: count * MemoryLayout<Float>.stride)
                    totalSamples += count
                }
                if status == .endOfStream { break }
            }
            // Drain the resampler tail after its final input buffer.
            while true {
                output.frameLength = 0
                var error: NSError?
                let status = converter.convert(to: output, error: &error) { _, state in
                    state.pointee = .endOfStream
                    return nil
                }
                if let error { throw error }
                if output.frameLength > 0 {
                    let count = Int(output.frameLength)
                    try Self.writeAll(fd: writeFD, pointer: output.floatChannelData![0], byteCount: count * MemoryLayout<Float>.stride)
                    totalSamples += count
                }
                if status == .endOfStream || output.frameLength == 0 { break }
            }
        }

        let bytes = totalSamples * MemoryLayout<Float>.stride
        if bytes > 0 {
            let mapped = mmap(nil, bytes, PROT_READ, MAP_SHARED, writeFD, 0)
            guard mapped != MAP_FAILED, let base = mapped else {
                throw PisaError.message(L("Не удалось отобразить буфер аудио в память"))
            }
            self.mappedBase = UnsafeRawPointer(base)
            self.mappedBytes = bytes
        } else {
            self.mappedBase = nil
            self.mappedBytes = 0
        }
        self.sampleCount = totalSamples
        self.fd = writeFD
        self.tempURL = rawURL
        // Unlink early so even an abrupt crash leaves no orphan PCM file behind.
        unlink(rawURL.path)
        succeeded = true
    }

    deinit {
        if let mappedBase, mappedBytes > 0 {
            munmap(UnsafeMutableRawPointer(mutating: mappedBase), mappedBytes)
        }
        if fd >= 0 {
            close(fd)
        }
        if let tempURL {
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    /// Copy `count` samples starting at `position` into `destination`, zero-filling out-of-range edges.
    func copySamples(at position: Int64, count: Int, into destination: inout [Float]) {
        guard count > 0 else { return }
        if destination.count != count {
            destination = [Float](repeating: 0, count: count)
        }
        let total = Int64(sampleCount)
        let leading = Int(min(Int64(count), max(0, -position)))
        let sourceStart = max(0, position)
        let available = sourceStart < total ? Int(min(Int64(count - leading), total - sourceStart)) : 0
        destination.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return }
            if leading > 0 {
                base.initialize(repeating: 0, count: leading)
            }
            if available > 0, let mappedBase {
                let src = mappedBase.assumingMemoryBound(to: Float.self).advanced(by: Int(sourceStart))
                base.advanced(by: leading).update(from: src, count: available)
            }
            let written = leading + available
            if written < count {
                base.advanced(by: written).initialize(repeating: 0, count: count - written)
            }
        }
    }

    func samples(at position: Int64, count: Int) -> [Float] {
        guard count > 0 else { return [] }
        var result = [Float](repeating: 0, count: count)
        copySamples(at: position, count: count, into: &result)
        return result
    }

    func samples(from start: Double, to end: Double, roundEndUp: Bool = false) -> [Float] {
        guard start.isFinite, end.isFinite, end > start else { return [] }
        let lower = max(0, min(sampleCount, Int(start * Self.sampleRate)))
        let upper = max(lower, min(sampleCount, roundEndUp ? Int(ceil(end * Self.sampleRate)) : Int(end * Self.sampleRate)))
        guard upper > lower else { return [] }
        return samples(at: Int64(lower), count: upper - lower)
    }

    func withUnsafeSamples<R>(_ body: (UnsafeBufferPointer<Float>) throws -> R) rethrows -> R {
        guard sampleCount > 0, let mappedBase else {
            return try body(UnsafeBufferPointer(start: nil, count: 0))
        }
        let ptr = mappedBase.assumingMemoryBound(to: Float.self)
        return try body(UnsafeBufferPointer(start: ptr, count: sampleCount))
    }

    private static func writeAll(fd: Int32, pointer: UnsafeRawPointer, byteCount: Int) throws {
        var written = 0
        while written < byteCount {
            let n = Darwin.write(fd, pointer.advanced(by: written), byteCount - written)
            if n < 0 {
                if errno == EINTR { continue }
                throw PisaError.message(L("Не удалось записать временный буфер аудио"))
            }
            written += n
        }
    }
}
