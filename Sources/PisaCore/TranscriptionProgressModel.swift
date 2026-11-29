import Foundation

/// Structured progress update emitted by the transcription pipeline.
/// `fraction` is the confirmed completed progress; `ceiling` is the upper bound
/// of the currently executing stage or unit of work for bounded intra-step pacing.
public struct TranscriptionProgressUpdate: Sendable, Equatable {
    public let fraction: Double
    public let ceiling: Double
    public let phase: String
    public let allowsCreep: Bool

    public init(fraction: Double, ceiling: Double? = nil, phase: String, allowsCreep: Bool = true) {
        let clampedFraction = Self.clamp(fraction)
        let rawCeiling = ceiling ?? clampedFraction
        let clampedCeiling = Self.clamp(max(clampedFraction, rawCeiling))
        self.fraction = clampedFraction
        self.ceiling = clampedFraction >= 1 ? 1 : min(0.99, clampedCeiling)
        self.phase = phase
        self.allowsCreep = allowsCreep && clampedFraction < 1 && self.ceiling > clampedFraction + 1e-6
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}

/// Calibrated, monotonic progress ranges for every stage of batch transcription.
/// Keeps the first uncommitted checkpoint below 0.45 and the entire first pass
/// (including deferred Qwen verification) at or below 0.85 so resume invariants hold.
public struct BatchProgressScale: Sendable, Equatable {
    public let hasEchoCancellation: Bool
    public let contextualVerification: Bool

    /// Cap for uncommitted Phase B progress before the very first checkpoint write.
    public static let uncommittedFirstRangeCeiling = 0.44
    /// Default headroom for bounded intra-step creep inside a multi-item stage.
    public static let defaultStepHeadroom = 0.018

    public init(hasEchoCancellation: Bool, contextualVerification: Bool) {
        self.hasEchoCancellation = hasEchoCancellation
        self.contextualVerification = contextualVerification
    }

    public var echoRange: ClosedRange<Double> {
        hasEchoCancellation ? 0.0...0.08 : 0.0...0.0
    }

    public var preparationRange: ClosedRange<Double> {
        hasEchoCancellation ? 0.08...0.20 : 0.0...0.16
    }

    public var modelLoadRange: ClosedRange<Double> {
        let start = preparationRange.upperBound
        return start...(start + 0.02)
    }

    public var recognitionRange: ClosedRange<Double> {
        let start = modelLoadRange.upperBound
        let end = contextualVerification ? 0.70 : 0.86
        return start...end
    }

    public var verificationPrepRange: ClosedRange<Double> {
        let start = recognitionRange.upperBound
        return start...(start + 0.04)
    }

    public var deferredVerifyRange: ClosedRange<Double> {
        let start = verificationPrepRange.upperBound
        let end = contextualVerification ? 0.85 : 0.96
        return start...end
    }

    public var firstPassCompleteFraction: Double {
        contextualVerification ? 0.85 : 0.96
    }

    public var contextualRange: ClosedRange<Double> {
        contextualVerification ? 0.85...0.96 : 0.96...0.96
    }

    public var finalizationRange: ClosedRange<Double> {
        0.96...0.99
    }

    public func interpolate(_ range: ClosedRange<Double>, unit: Double) -> Double {
        let t: Double
        if !unit.isFinite { t = 0 }
        else { t = min(max(unit, 0), 1) }
        return range.lowerBound + (range.upperBound - range.lowerBound) * t
    }

    /// Computes a safe creep ceiling for an in-flight unit of work within `stageRange`.
    public func ceiling(from fraction: Double, stepEnd: Double, stageRange: ClosedRange<Double>,
                        cap: Double? = nil) -> Double {
        let maxBound = min(stageRange.upperBound, cap ?? stageRange.upperBound, 0.99)
        let candidate = max(stepEnd, min(maxBound, fraction + Self.defaultStepHeadroom))
        return max(fraction, min(maxBound, candidate))
    }
}

/// Smoothly advances displayed progress within the confirmed step's ceiling during
/// long atomic operations (model loading, slow Qwen decodes, quiet-mode pacing)
/// while guaranteeing monotonicity and never crossing stage or checkpoint ceilings.
public struct TranscriptionProgressPacer: Sendable, Equatable {
    public private(set) var displayed: Double = 0
    public private(set) var confirmed: Double = 0
    public private(set) var ceiling: Double = 0
    public private(set) var allowsCreep: Bool = false
    private var anchorDisplayed: Double = 0
    private var lastAdvanceTime: TimeInterval = 0

    /// Fraction of remaining headroom approached asymptotically during a single step.
    public static let asymptoteRatio = 0.92
    /// Exponential time constant (seconds) governing smooth intra-step advancement.
    public static let defaultTimeConstant: TimeInterval = 6.0

    public init(initial: Double = 0, at now: TimeInterval = 0) {
        reset(initial: initial, at: now)
    }

    public mutating func reset(initial: Double = 0, at now: TimeInterval = 0) {
        let clamped = Self.clamp(initial)
        displayed = clamped
        confirmed = clamped
        ceiling = clamped
        allowsCreep = false
        anchorDisplayed = clamped
        lastAdvanceTime = now
    }

    @discardableResult
    public mutating func receive(_ update: TranscriptionProgressUpdate, at now: TimeInterval) -> Double {
        receive(fraction: update.fraction, ceiling: update.ceiling, allowsCreep: update.allowsCreep, at: now)
    }

    @discardableResult
    public mutating func receive(fraction: Double, ceiling: Double? = nil, allowsCreep: Bool = true,
                                 at now: TimeInterval) -> Double {
        let clamped = Self.clamp(fraction)
        if clamped >= 1 {
            confirmed = 1
            self.ceiling = 1
            displayed = 1
            anchorDisplayed = 1
            self.allowsCreep = false
            lastAdvanceTime = now
            return displayed
        }
        let targetCeiling = Self.clamp(max(clamped, ceiling ?? clamped))
        let confirmedAdvanced = clamped > confirmed + 1e-6
        confirmed = max(confirmed, clamped)
        let boundedCeiling = max(confirmed, min(0.99, targetCeiling))
        let ceilingAdvanced = boundedCeiling > self.ceiling + 1e-6
        self.ceiling = max(self.ceiling, boundedCeiling)
        if confirmed > displayed {
            displayed = confirmed
        }
        self.allowsCreep = allowsCreep && self.ceiling > displayed + 1e-6
        if confirmedAdvanced || ceilingAdvanced || !self.allowsCreep {
            anchorDisplayed = displayed
            lastAdvanceTime = now
        }
        return displayed
    }

    public mutating func pause(at now: TimeInterval) {
        allowsCreep = false
        anchorDisplayed = displayed
        lastAdvanceTime = now
    }

    @discardableResult
    public mutating func tick(at now: TimeInterval, timeConstant: TimeInterval = defaultTimeConstant) -> Double {
        guard allowsCreep, ceiling > displayed + 1e-6 else { return displayed }
        let elapsed = max(0, now - lastAdvanceTime)
        guard elapsed > 0, timeConstant > 0 else { return displayed }
        let limit = min(0.99, anchorDisplayed + (ceiling - anchorDisplayed) * Self.asymptoteRatio)
        guard limit > displayed + 1e-7 else { return displayed }
        let eased = anchorDisplayed + (limit - anchorDisplayed) * (1 - exp(-elapsed / timeConstant))
        displayed = max(displayed, min(limit, eased))
        return displayed
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }
}
