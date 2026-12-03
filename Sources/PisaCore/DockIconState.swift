import Foundation

/// High-level visual state of the Pisa application icon in the macOS Dock.
public enum DockIconState: Equatable, Sendable {
    case idle
    case recording
    case transcribing(progress: Double?)

    /// Quantized render key used to deduplicate Dock icon redraws.
    public var renderKey: DockIconRenderKey {
        switch self {
        case .idle:
            return .idle
        case .recording:
            return .recording(pulseFrame: nil)
        case .transcribing(let progress):
            let fraction = Self.fillFraction(for: progress)
            let step = min(max(Int((fraction * 50).rounded()), 4), 50)
            return .transcribing(step: step)
        }
    }

    /// Resolves the Dock icon state from live recording and transcription flags.
    public static func resolve(isRecording: Bool, isTranscribing: Bool, progress: Double?) -> DockIconState {
        if isRecording {
            return .recording
        }
        guard isTranscribing else {
            return .idle
        }
        let sanitized: Double?
        if let progress, progress.isFinite {
            sanitized = min(max(progress, 0), 1)
        } else {
            sanitized = nil
        }
        return .transcribing(progress: sanitized)
    }

    /// Computes the visible progress-bar fill fraction for a raw progress value.
    public static func fillFraction(for progress: Double?) -> Double {
        guard let progress, progress.isFinite else { return 0.12 }
        return max(0.08, min(1.0, progress))
    }

    /// Computes the visible progress-bar fill fraction for a quantized 2% step (`4...50`).
    public static func fillFraction(forStep step: Int) -> Double {
        Double(min(max(step, 4), 50)) / 50.0
    }
}

/// Timing and ring geometry for the recording Dock icon pulse ("Calm pulse", 3.6 s cycle).
public enum DockIconRecordingPulse {
    /// Total duration of one pulse cycle in seconds.
    public static let cycleDuration: TimeInterval = 3.6
    /// Number of active expanding-ring steps in a cycle (`18/25 = 0.72`).
    public static let activeSteps = 18
    /// Total number of discrete steps in a cycle (`7/25 = 0.28` calm pause).
    public static let totalSteps = 25
    /// Interval between discrete pulse ticks (`0.144` s, ~7 fps).
    public static let stepInterval: TimeInterval = cycleDuration / Double(totalSteps)

    /// Visual parameters for a single expanding ring frame.
    public struct RingStyle: Equatable, Sendable {
        public let radius: Double
        public let alpha: Double

        public init(radius: Double, alpha: Double) {
            self.radius = radius
            self.alpha = alpha
        }
    }

    /// Maps an arbitrary tick index to an active frame index (`0..<activeSteps`) or `nil` during the pause phase.
    public static func frameIndex(forTick tick: Int) -> Int? {
        let phase = ((tick % totalSteps) + totalSteps) % totalSteps
        return phase < activeSteps ? phase : nil
    }

    /// Computes the eased ring radius and opacity for an active pulse frame (`0..<activeSteps`).
    public static func ringStyle(forFrame frame: Int) -> RingStyle? {
        guard frame >= 0 && frame < activeSteps else { return nil }
        let progress = Double(frame) / Double(activeSteps)
        let ease = 1.0 - (1.0 - progress) * (1.0 - progress)
        let radius = 54.0 + 62.0 * ease
        let alpha = (1.0 - progress) * 0.48
        return RingStyle(radius: radius, alpha: alpha)
    }
}

/// Deduplicated render identifier for `DockIconState` (`step` in `4...50`, 2% increments).
public enum DockIconRenderKey: Equatable, Hashable, Sendable {
    case idle
    case recording(pulseFrame: Int?)
    case transcribing(step: Int)
}
