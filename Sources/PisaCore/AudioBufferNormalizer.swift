import AVFoundation
import Foundation

/// Converts heterogeneous device capture buffers into a single canonical PCM format
/// (48 kHz mono non-interleaved Float32 by default) so live device switches never fail
/// AVAudioFile writes or desynchronize sample rates across tracks.
public final class AudioBufferNormalizer {
    public static let canonicalSampleRate: Double = 48_000
    public static let canonicalChannels: AVAudioChannelCount = 1

    public static var canonicalFormat: AVAudioFormat {
        AVAudioFormat(standardFormatWithSampleRate: canonicalSampleRate, channels: canonicalChannels)!
    }

    public let outputFormat: AVAudioFormat
    private var inputFormat: AVAudioFormat?
    private var inputStride: Int?
    private var converter: AVAudioConverter?
    private var intermediateMonoFormat: AVAudioFormat?

    public init(outputFormat: AVAudioFormat = AudioBufferNormalizer.canonicalFormat) {
        precondition(
            outputFormat.commonFormat == .pcmFormatFloat32
                && outputFormat.channelCount == 1
                && !outputFormat.isInterleaved,
            "AudioBufferNormalizer requires mono non-interleaved Float32 output"
        )
        self.outputFormat = outputFormat
    }

    public func reset() {
        converter?.reset()
        converter = nil
        inputFormat = nil
        inputStride = nil
        intermediateMonoFormat = nil
    }

    public func normalize(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0 else { return nil }

        if Self.matchesFormat(buffer.format, outputFormat), buffer.stride == 1 {
            if inputFormat != nil {
                reset()
            }
            return Self.sanitizeIfNeeded(buffer, format: outputFormat)
        }

        var flushedTail: AVAudioPCMBuffer?
        if let existing = inputFormat,
           !Self.matchesFormat(existing, buffer.format) || inputStride != buffer.stride {
            flushedTail = try flush()
        }

        let sourceBuffer: AVAudioPCMBuffer
        if converter == nil {
            if buffer.stride == 1, let directConverter = Self.makeConverter(from: buffer.format, to: outputFormat) {
                inputFormat = buffer.format
                inputStride = buffer.stride
                converter = directConverter
                intermediateMonoFormat = nil
                sourceBuffer = buffer
            } else {
                guard let mono = Self.extractMonoFloatBuffer(from: buffer),
                      let monoConverter = Self.makeConverter(from: mono.format, to: outputFormat) else {
                    throw PisaError.message(PisaL10n.tr("Источник звука передал неподдерживаемый формат"))
                }
                inputFormat = buffer.format
                inputStride = buffer.stride
                intermediateMonoFormat = mono.format
                converter = monoConverter
                sourceBuffer = mono
            }
        } else if intermediateMonoFormat != nil {
            guard let mono = Self.extractMonoFloatBuffer(from: buffer) else {
                throw PisaError.message(PisaL10n.tr("Источник звука передал неподдерживаемый формат"))
            }
            sourceBuffer = mono
        } else {
            sourceBuffer = buffer
        }

        guard let activeConverter = converter else {
            throw PisaError.message(PisaL10n.tr("Не удалось подготовить конвертер аудио"))
        }

        let totalFrames = Int(sourceBuffer.frameLength)
        let ratio = outputFormat.sampleRate / sourceBuffer.format.sampleRate
        let chunkCapacity = AVAudioFrameCount(max(256, Int(ceil(Double(totalFrames) * ratio)) + 512))
        var chunks: [AVAudioPCMBuffer] = []
        if let flushedTail, flushedTail.frameLength > 0 {
            chunks.append(flushedTail)
        }
        var frameOffset = 0

        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: chunkCapacity) else {
                throw PisaError.message(PisaL10n.tr("Не удалось выделить буфер преобразования аудио"))
            }
            var conversionError: NSError?
            let status = activeConverter.convert(to: output, error: &conversionError) { requestedPackets, inputStatus in
                let remaining = totalFrames - frameOffset
                guard remaining > 0 else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                let packetLimit = max(1, Int(requestedPackets))
                if frameOffset == 0 && remaining <= packetLimit {
                    frameOffset = totalFrames
                    inputStatus.pointee = .haveData
                    return sourceBuffer
                }
                let take = min(remaining, packetLimit)
                guard let slice = Self.sliceBuffer(sourceBuffer, offset: frameOffset, count: take) else {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                frameOffset += take
                inputStatus.pointee = .haveData
                return slice
            }
            if let conversionError {
                throw conversionError
            }
            if status == .error {
                throw PisaError.message(PisaL10n.tr("Не удалось преобразовать формат аудио"))
            }
            if output.frameLength > 0 {
                chunks.append(output)
            }
            if status != .haveData || output.frameLength == 0 {
                break
            }
        }

        guard !chunks.isEmpty else { return nil }
        let merged: AVAudioPCMBuffer
        if chunks.count == 1 {
            merged = chunks[0]
        } else {
            let totalFrames = chunks.reduce(AVAudioFrameCount(0)) { $0 + $1.frameLength }
            guard let combined = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: totalFrames),
                  let dst = combined.floatChannelData?[0] else {
                throw PisaError.message(PisaL10n.tr("Не удалось объединить преобразованные кадры аудио"))
            }
            var offset = 0
            for chunk in chunks {
                guard let src = chunk.floatChannelData?[0] else { continue }
                let count = Int(chunk.frameLength)
                dst.advanced(by: offset).update(from: src, count: count)
                offset += count
            }
            combined.frameLength = AVAudioFrameCount(offset)
            merged = combined
        }

        Self.sanitizeInPlace(merged)
        return merged.frameLength > 0 ? merged : nil
    }

    public func flush() throws -> AVAudioPCMBuffer? {
        guard let activeConverter = converter else { return nil }
        defer { reset() }

        let chunkCapacity: AVAudioFrameCount = 2048
        var chunks: [AVAudioPCMBuffer] = []
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: chunkCapacity) else {
                throw PisaError.message(PisaL10n.tr("Не удалось выделить буфер преобразования аудио"))
            }
            var conversionError: NSError?
            let status = activeConverter.convert(to: output, error: &conversionError) { _, inputStatus in
                inputStatus.pointee = .endOfStream
                return nil
            }
            if let conversionError {
                throw conversionError
            }
            if status == .error {
                throw PisaError.message(PisaL10n.tr("Не удалось завершить преобразование аудио"))
            }
            if output.frameLength > 0 {
                chunks.append(output)
            }
            if status == .endOfStream || output.frameLength == 0 {
                break
            }
        }

        guard !chunks.isEmpty else { return nil }
        let totalFrames = chunks.reduce(AVAudioFrameCount(0)) { $0 + $1.frameLength }
        guard let combined = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: totalFrames),
              let dst = combined.floatChannelData?[0] else {
            return nil
        }
        var offset = 0
        for chunk in chunks {
            guard let src = chunk.floatChannelData?[0] else { continue }
            let count = Int(chunk.frameLength)
            dst.advanced(by: offset).update(from: src, count: count)
            offset += count
        }
        combined.frameLength = AVAudioFrameCount(offset)
        Self.sanitizeInPlace(combined)
        return combined.frameLength > 0 ? combined : nil
    }

    private static func sliceBuffer(_ buffer: AVAudioPCMBuffer, offset: Int, count: Int) -> AVAudioPCMBuffer? {
        guard count > 0, offset >= 0, offset + count <= Int(buffer.frameLength), buffer.stride == 1 else {
            return nil
        }
        let bytesPerFrame = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0,
              let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)) else {
            return nil
        }
        slice.frameLength = AVAudioFrameCount(count)
        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(slice.mutableAudioBufferList)
        guard srcList.count == dstList.count else { return nil }
        let byteOffset = offset * bytesPerFrame
        let byteCount = count * bytesPerFrame
        for index in 0..<srcList.count {
            guard let srcData = srcList[index].mData, let dstData = dstList[index].mData else { return nil }
            dstData.copyMemory(from: srcData.advanced(by: byteOffset), byteCount: byteCount)
            dstList[index].mDataByteSize = UInt32(byteCount)
        }
        return slice
    }

    private static func makeConverter(from source: AVAudioFormat, to target: AVAudioFormat) -> AVAudioConverter? {
        guard let converter = AVAudioConverter(from: source, to: target) else { return nil }
        converter.primeMethod = .none
        return converter
    }

    private static func matchesFormat(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        let lhsDesc = lhs.streamDescription.pointee
        let rhsDesc = rhs.streamDescription.pointee
        return lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
            && lhsDesc.mFormatID == rhsDesc.mFormatID
            && lhsDesc.mFormatFlags == rhsDesc.mFormatFlags
            && lhsDesc.mBytesPerFrame == rhsDesc.mBytesPerFrame
            && lhsDesc.mBitsPerChannel == rhsDesc.mBitsPerChannel
    }

    private static func sanitizeIfNeeded(_ buffer: AVAudioPCMBuffer, format: AVAudioFormat) -> AVAudioPCMBuffer {
        let count = Int(buffer.frameLength)
        guard count > 0, let source = buffer.floatChannelData?[0] else { return buffer }
        for i in 0..<count where !source[i].isFinite {
            guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
                  let dst = copy.floatChannelData?[0] else { return buffer }
            copy.frameLength = buffer.frameLength
            for j in 0..<count {
                let value = source[j]
                dst[j] = value.isFinite ? value : 0
            }
            return copy
        }
        return buffer
    }

    private static func sanitizeInPlace(_ buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        guard count > 0, let samples = buffer.floatChannelData?[0] else { return }
        for i in 0..<count where !samples[i].isFinite {
            samples[i] = 0
        }
    }

    private static func extractMonoFloatBuffer(from buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = mono.floatChannelData?[0] else {
            return nil
        }
        mono.frameLength = buffer.frameLength
        let scale = 1.0 / Float(channels)
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            if buffer.format.isInterleaved {
                guard let raw = list.first?.mData else { return nil }
                let src = raw.assumingMemoryBound(to: Float.self)
                for frame in 0..<frames {
                    var sum: Float = 0
                    let base = frame * channels
                    for ch in 0..<channels {
                        let sample = src[base + ch]
                        if sample.isFinite { sum += sample }
                    }
                    dst[frame] = sum * scale
                }
            } else {
                guard let src = buffer.floatChannelData else { return nil }
                let stride = buffer.stride
                for frame in 0..<frames {
                    var sum: Float = 0
                    let idx = frame * stride
                    for ch in 0..<channels {
                        let sample = src[ch][idx]
                        if sample.isFinite { sum += sample }
                    }
                    dst[frame] = sum * scale
                }
            }
        case .pcmFormatInt16:
            let int16Scale = scale / 32_768.0
            if buffer.format.isInterleaved {
                guard let raw = list.first?.mData else { return nil }
                let src = raw.assumingMemoryBound(to: Int16.self)
                for frame in 0..<frames {
                    var sum: Float = 0
                    let base = frame * channels
                    for ch in 0..<channels {
                        sum += Float(src[base + ch])
                    }
                    dst[frame] = sum * int16Scale
                }
            } else {
                guard let src = buffer.int16ChannelData else { return nil }
                let stride = buffer.stride
                for frame in 0..<frames {
                    var sum: Float = 0
                    let idx = frame * stride
                    for ch in 0..<channels {
                        sum += Float(src[ch][idx])
                    }
                    dst[frame] = sum * int16Scale
                }
            }
        case .pcmFormatInt32:
            let int32Scale = scale / 2_147_483_648.0
            if buffer.format.isInterleaved {
                guard let raw = list.first?.mData else { return nil }
                let src = raw.assumingMemoryBound(to: Int32.self)
                for frame in 0..<frames {
                    var sum: Double = 0
                    let base = frame * channels
                    for ch in 0..<channels {
                        sum += Double(src[base + ch])
                    }
                    dst[frame] = Float(sum * Double(int32Scale))
                }
            } else {
                guard let src = buffer.int32ChannelData else { return nil }
                let stride = buffer.stride
                for frame in 0..<frames {
                    var sum: Double = 0
                    let idx = frame * stride
                    for ch in 0..<channels {
                        sum += Double(src[ch][idx])
                    }
                    dst[frame] = Float(sum * Double(int32Scale))
                }
            }
        default:
            return nil
        }

        return mono
    }
}
