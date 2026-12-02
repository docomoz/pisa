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
            return .recording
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

/// Deduplicated render identifier for `DockIconState` (`step` in `4...50`, 2% increments).
public enum DockIconRenderKey: Equatable, Hashable, Sendable {
    case idle
    case recording
    case transcribing(step: Int)
}
