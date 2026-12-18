import Foundation

public enum AudioTrackKind: Sendable {
    case systemAudio
    case microphone
}

public enum AudioTimelineAction: Equatable, Sendable {
    case write(leadingSilenceFrames: Int64, skipPrefixFrames: Int)
    case ignore
    case reject(String)
}

/// Preserve host-clock gaps in the PCM timeline so both tracks stay aligned.
public enum AudioTimeline {
    /// Allow up to 5 minutes of silence fill on microphone reconnections (AirPods handshake, USB replug)
    /// while still rejecting multi-megabyte driver clock jumps.
    public static let maxMicrophonePositiveGapSeconds: Double = 300
    /// Allow up to 5 seconds of overlap when a restarted AVCaptureSession delivers earlier timestamps.
    public static let maxMicrophoneNegativeOverlapSeconds: Double = 5
    public static let maxFutureTimestampSkewSeconds: Double = 5

    public static func adjustment(timestamp: Double, firstTimestamp: Double, framesWritten: Int64, sampleRate: Double) -> Int64 {
        guard timestamp.isFinite, firstTimestamp.isFinite, sampleRate.isFinite, sampleRate > 0 else { return 0 }
        let delta = (timestamp - firstTimestamp) * sampleRate - Double(framesWritten)
        guard delta.isFinite, abs(delta) < Double(Int64.max) else { return 0 }
        return abs(delta) >= sampleRate * 0.01 ? Int64(delta.rounded()) : 0
    }

    public static func action(
        track: AudioTrackKind,
        timestamp: Double,
        firstTimestamp: Double,
        hostNow: Double,
        framesWritten: Int64,
        bufferFrameCount: Int,
        sampleRate: Double
    ) -> AudioTimelineAction {
        guard timestamp.isFinite, firstTimestamp.isFinite, hostNow.isFinite,
              sampleRate.isFinite, sampleRate > 0, framesWritten >= 0 else {
            return .reject(PisaL10n.tr("Источник звука передал некорректное время. Запись остановлена, полученное аудио сохранено"))
        }
        guard timestamp <= hostNow + maxFutureTimestampSkewSeconds else {
            return .reject(PisaL10n.tr("Источник звука передал неверную временную метку. Полученное аудио сохранено"))
        }
        guard bufferFrameCount > 0 else {
            return .ignore
        }
        let rawDelta = (timestamp - firstTimestamp) * sampleRate - Double(framesWritten)
        guard rawDelta.isFinite, abs(rawDelta) < Double(Int64.max) else {
            return .reject(PisaL10n.tr("Источник звука передал некорректное время. Запись остановлена, полученное аудио сохранено"))
        }
        let gap = adjustment(timestamp: timestamp, firstTimestamp: firstTimestamp, framesWritten: framesWritten, sampleRate: sampleRate)
        if gap > 0 {
            if track == .microphone {
                let maxGap = Int64((sampleRate * maxMicrophonePositiveGapSeconds).rounded())
                if gap > maxGap {
                    return .reject(PisaL10n.tr("Микрофон прервался на слишком долгое время. Запись остановлена, полученное аудио сохранено"))
                }
            }
            return .write(leadingSilenceFrames: gap, skipPrefixFrames: 0)
        }
        if gap < 0 {
            if track == .microphone {
                let maxOverlap = Int64((sampleRate * maxMicrophoneNegativeOverlapSeconds).rounded())
                if gap < -maxOverlap {
                    return .reject(PisaL10n.tr("Источник звука передал некорректный сдвиг времени. Запись остановлена, полученное аудио сохранено"))
                }
            }
            if gap <= -Int64(bufferFrameCount) {
                return .ignore
            }
            return .write(leadingSilenceFrames: 0, skipPrefixFrames: Int(-gap))
        }
        return .write(leadingSilenceFrames: 0, skipPrefixFrames: 0)
    }
}
